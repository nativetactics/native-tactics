/* Mario 1.9.0 experiment. Included after MIN input adapters in game_patches.c.
   Native screen ray / physics picking, exploration movement and camera input.
   No Npad events or keyboard presses are manufactured. */
#ifndef MARIO_POINT_DIAG
#define MARIO_POINT_DIAG 0
#endif
typedef struct { float origin[3],direction[3]; } MarioScreenRay;
_Static_assert(sizeof(MarioScreenRay)==24,"C++ screen-ray indirect return ABI");
static uint64_t mario_point_tick;
static uint32_t mario_point_buttons;
static int mario_point_target_active;
static float mario_point_target[3],mario_point_last_distance;
static unsigned mario_point_stalled;
static uint8_t *mario_point_owner;
static double mario_exploration_last_update;

/* Original GameActions::CheckState uses the current menu/cinematic/input-lock
   counters; pointer handling must obey the same CanMove gates as native keys. */
static uint8_t *mario_pointer_actions(void){
 uint8_t *context_slot=*(uint8_t **)(mario_mouse_base+0x316ade0);
 uint8_t *context=context_slot?*(uint8_t **)context_slot:NULL;
 if(!context)return NULL;
 int player=0;
 return ((uint8_t *(*)(uint8_t *,int *,int))(mario_mouse_base+0x8afc88))(context,&player,0);
}
static int mario_pointer_can_act(uint64_t enum_got){
 uint8_t *actions=mario_pointer_actions();
 void *shared_context=NULL;
 return actions&&((int(*)(uint8_t *,void **,void *))(mario_mouse_base+0x8a854c))(actions,&shared_context,*(void **)(mario_mouse_base+enum_got));
}

/* Visible-figure bounds come from the target's own scene-graph node:
   Game::Actor::Entity+0x210 is its Core_GraphObject (vtable 2dda970), whose
   +0x180 holds the engine-maintained world oriented box (centre followed by
   three half-axis vectors, i.e. the graph transform applied to the bind-pose
   model bounds). Physics only carries body collision, so heads/ears are
   tested against this box. The box is not re-fit to the animation, so a
   tilted/raised head pokes out of its top (Peach's ears-over-cover click in
   the physical Test9 battle missed it by ~0.01 ray units). The same graph
   keeps the animated "HeadTop_Matrix" locator in its matrix property table
   (Core graph +0x98, list +0x30: entries with the name at +0x20 and the
   world 4x4 at *entry; bound by the combat HUD in 0x27d27c via 0xecb08 /
   0xf84fc). The box is grown along its own axes just enough to contain
   that live locator, so the visible head counts while the cover rule
   (distance < first non-target physics hit) is untouched. */
static const float *mario_graph_matrix_property(uint8_t *graph,const char *name){
 uint8_t *list=graph+0x98+0x30;
 uint8_t **entries=*(uint8_t ***)(list+0x8);
 int count=*(const int32_t *)(list+0x10);
 if(!entries||count<1||count>512)return NULL;
 for(int i=0;i<count;i++){
  uint8_t *entry=entries[i];
  if(!entry)continue;
  const char *label=entry[0x2f]?*(const char **)(entry+0x20):(const char *)(entry+0x20);
  if(label&&!strcmp(label,name))return *(const float **)entry;
 }
 return NULL;
}
static int mario_graph_bounds_hit(uint8_t *actor,const MarioScreenRay *ray,float *distance,float *extent){
 uint8_t *graph=actor?*(uint8_t **)(actor+0x210):NULL;
 if(!graph||*(uintptr_t *)graph!=(uintptr_t)(mario_mouse_base+0x2dda970))return 0;
 const float *box=(const float *)(graph+0x180);
 const float *head=mario_graph_matrix_property(graph,"HeadTop_Matrix");
 float head_at[3];
 int have_head=head!=NULL;
 for(unsigned i=0;have_head&&i<3;i++){head_at[i]=head[12+i];have_head=isfinite(head_at[i]);}
 float enter=0.f,leave=1e30f,largest=0.f;
 for(unsigned a=0;a<3;a++){
  const float *axis=box+3+a*3;
  float length=sqrtf(axis[0]*axis[0]+axis[1]*axis[1]+axis[2]*axis[2]);
  if(!isfinite(length)||length<0.01f||length>20.f)return 0;
  float centre=0.f,slope=0.f,head_offset=0.f;
  for(unsigned i=0;i<3;i++){
   if(!isfinite(box[i]))return 0;
   centre+=(box[i]-ray->origin[i])*axis[i]/length;
   slope+=ray->direction[i]*axis[i]/length;
   if(have_head)head_offset+=(head_at[i]-box[i])*axis[i]/length;
  }
  float low=-length,high=length;
  /* A locator far outside the figure is not this figure's head. */
  if(have_head&&fabsf(head_offset)<=3.f*length){if(head_offset<low)low=head_offset;if(head_offset>high)high=head_offset;}
  if(high-low>largest)largest=high-low;
  if(fabsf(slope)<1e-6f){if(-centre<low||-centre>high)return 0;continue;}
  float t0=(centre+low)/slope,t1=(centre+high)/slope;
  if(t0>t1){float t=t0;t0=t1;t1=t;}
  if(t0>enter)enter=t0;
  if(t1<leave)leave=t1;
  if(enter>leave)return 0;
 }
 *distance=enter;if(extent)*extent=largest;
 return 1;
}
static int mario_world_pick_entity(float out[3],int ground_only,uint8_t **entity,uint8_t *targets,int *target_index){
 if(entity)*entity=NULL;
 if(target_index)*target_index=-1;
 uint8_t *world_slot=*(uint8_t **)(mario_mouse_base+0x3178898);
 uint8_t *world=world_slot?*(uint8_t **)world_slot:NULL;
 uint8_t *physics=world?*(uint8_t **)(world+0x20b0):NULL;
 uint8_t *camera=*(uint8_t **)(mario_mouse_base+0x317a890);
 if(!physics||!camera)return 0;
 int32_t *rect=(int32_t *)(camera+0x280);
 if(rect[2]<=rect[0]||rect[3]<=rect[1])return 0;
 float screen[]={rect[0]+mario_mouse_frame.x*(rect[2]-rect[0])/1280.f,
                 rect[1]+mario_mouse_frame.y*(rect[3]-rect[1])/720.f};
 MarioScreenRay ray=((MarioScreenRay(*)(float *,uint8_t *))(mario_mouse_base+0x10e7a88))(screen,camera);
 float end[3];
 for(unsigned i=0;i<3;i++){
  if(!isfinite(ray.origin[i])||!isfinite(ray.direction[i]))return 0;
  end[i]=ray.origin[i]+1000.f*ray.direction[i];
 }
 /* Same automatic MP_RayCastHits/Core_RayCastResult layout and cleanup as
    the original cursor pick at 4a9f4c, without its transform writes. */
 /* Core's inline hit array has four 0x60-byte records at +100. */
 _Alignas(16) uint8_t hits[0x300]={0};
 *(void **)(hits+8)=hits+0x20;
 *(uint32_t *)(hits+0x14)=0x80000008u;*(uint32_t *)(hits+0x18)=8;
 *(uintptr_t *)(hits+0x60)=*(uintptr_t *)(mario_mouse_base+0x31727f0)+16;
 *(uintptr_t *)(hits+0xc8)=*(uintptr_t *)(mario_mouse_base+0x316b8b8);
 *(uintptr_t *)(hits+0xd0)=*(uintptr_t *)(mario_mouse_base+0x31727f8)+16;
 *(void **)(hits+0xe0)=hits+0x100;
 *(uint32_t *)(hits+0xec)=0x80000004u;*(uint32_t *)(hits+0xf0)=4;
 _Alignas(16) uint8_t parameters[0x50]={0};
 if(targets){
  /* Original scene query: include the usual layers, collect intersected
     actors rather than shortening the ray at the first cover surface.
     Selection is still restricted to the game's existing target list. */
  *(uint32_t *)parameters=0x8fffffdeu;
  *(uint32_t *)(parameters+8)=0xffffffffu;
  *(uint32_t *)(parameters+0xc)=0xffffffffu;
  *(void **)(parameters+0x18)=parameters+0x30;
  *(uint32_t *)(parameters+0x24)=0x80000001u;
  *(uint32_t *)(parameters+0x28)=1;
 }
 int found=((int(*)(uint8_t *,float *,float *,uint8_t *,void *))(mario_mouse_base+0x42be18))(physics,ray.origin,end,hits,targets?parameters:NULL);
 if(targets){
  int count=*(int *)(targets+0x18),n=*(int *)(hits+0x10),records=*(int *)(hits+0xe8),picked=-1;
  uint8_t **list=*(uint8_t ***)(targets+0x10),**actors=*(uint8_t ***)(hits+8),*details=*(uint8_t **)(hits+0xe0);
  float nearest=1e30f,occluder=1e30f;found=0;int source=0;
  if(count>0&&count<=1024&&list&&actors&&details&&n>=0&&n==records&&n<=65536){
   for(int h=0;h<n;h++){
    float distance=*(float *)(details+h*0x60+0x20);
    if(!isfinite(distance)||distance<0)continue;
    int target=-1;
    for(int i=0;actors[h]&&i<count;i++){
     uint8_t *fighter=list[i]?((uint8_t *(*)(uint8_t *))(mario_mouse_base+0x26c3c8))(list[i]):NULL;
     if(fighter&&*(uint8_t **)(fighter+0x8d8)==actors[h]){target=i;break;}
    }
    if(target<0){if(distance<occluder)occluder=distance;continue;}
    if(distance>=nearest)continue;
    nearest=distance;picked=target;found=1;source=1;
    if(entity)*entity=actors[h];memcpy(out,details+h*0x60,12);
   }
   /* Parts of the visible figure without collision (head, ears): the
      target's native graph bounds grown to its HeadTop locator. Occlusion
      is judged at the point where this ray reaches the target's figure, not
      at its centre. Cover the target stands against (a nearer surface no
      farther in front of that point than the figure's own size) is the one
      the game draws the target's outline through, and its collision is a
      little larger than its mesh at the edges, so it does not hide the part
      of the figure under the pointer; anything farther in front still
      does. The physics loop above already lets the target's own collision
      win through cover the same way. */
   for(int i=0;i<count;i++){
    uint8_t *fighter=list[i]?((uint8_t *(*)(uint8_t *))(mario_mouse_base+0x26c3c8))(list[i]):NULL;
    uint8_t *actor=fighter?*(uint8_t **)(fighter+0x8d8):NULL;
    float distance,extent=0.f;
    if(!mario_graph_bounds_hit(actor,&ray,&distance,&extent)||distance>=nearest)continue;
    if(occluder<distance-extent)continue;
    if(occluder<distance)source=3;else source=2;
    nearest=distance;picked=i;found=1;
    if(entity)*entity=actor;
    for(unsigned k=0;k<3;k++)out[k]=ray.origin[k]+distance*ray.direction[k];
   }
  }
  if(target_index)*target_index=picked;
  fprintf(stderr,"[mario-point] aim ray intersections %d records %d selected target %d via %s distance %.3f occluder %.3f\n",n,records,picked,source==3?"graph-bounds behind adjacent cover":source==2?"graph-bounds":source==1?"physics":"none",nearest,occluder);
 }else if(found){
  if(entity)*entity=*(uint8_t **)hits;
  float *hit=((float *(*)(uint8_t *))(mario_mouse_base+0x14b390))(hits+0x60);
  for(unsigned i=0;i<3;i++)out[i]=hit[i];
  fprintf(stderr,"[mario-point] pick screen %.1f,%.1f hit %.3f,%.3f,%.3f normal %.2f,%.2f,%.2f\n",screen[0],screen[1],out[0],out[1],out[2],hit[3],hit[4],hit[5]);
  if(!isfinite(out[0])||!isfinite(out[1])||!isfinite(out[2])||(ground_only&&hit[4]<0.45f))found=0;
 }else fprintf(stderr,"[mario-point] pick screen %.1f,%.1f missed\n",screen[0],screen[1]);
 ((void(*)(uint8_t *))(mario_mouse_base+0x11d438))(hits+0xe0);
 uintptr_t *allocator=*(uintptr_t **)(hits+0xc8);
 ((void(*)(uint8_t *))*allocator)(hits+0xb0);
 void *array=*(void **)(hits+8);
 if(array&&(array!=hits+0x20||!(*(uint32_t *)(hits+0x14)&0x80000000u)))
  ((void(*)(void *))(mario_mouse_base+0x20c))(array);
 return found;
}
static int mario_world_pick(float out[3],int ground_only){return mario_world_pick_entity(out,ground_only,NULL,NULL,NULL);}
/* Screen ray through the native camera (normalised 0..1 coordinates). */
static int mario_screen_ray(float nx,float ny,MarioScreenRay *ray){
 uint8_t *camera=*(uint8_t **)(mario_mouse_base+0x317a890);
 if(!camera)return 0;
 int32_t *rect=(int32_t *)(camera+0x280);
 if(rect[2]<=rect[0]||rect[3]<=rect[1])return 0;
 float screen[]={rect[0]+nx*(rect[2]-rect[0]),rect[1]+ny*(rect[3]-rect[1])};
 *ray=((MarioScreenRay(*)(float *,uint8_t *))(mario_mouse_base+0x10e7a88))(screen,camera);
 for(unsigned i=0;i<3;i++)if(!isfinite(ray->origin[i])||!isfinite(ray->direction[i]))return 0;
 return 1;
}
static const char *mario_rtti_name(uint8_t *object){
 uintptr_t vptr=*(uintptr_t *)object;
 if(vptr<(uintptr_t)mario_mouse_base||vptr>(uintptr_t)mario_mouse_base+0x3400000)return "?";
 uint8_t *ti=*(uint8_t **)(vptr-8);
 if((uintptr_t)ti<(uintptr_t)mario_mouse_base||(uintptr_t)ti>(uintptr_t)mario_mouse_base+0x3400000)return "?";
 const char *n=*(const char **)(ti+8);
 return ((uintptr_t)n>(uintptr_t)mario_mouse_base&&(uintptr_t)n<(uintptr_t)mario_mouse_base+0x3400000)?n:"?";
}
/* World interactions. Game::Interact::Interaction components live in the
   native interact manager's first array (global 0x3178e08, +0x78/+0x80).
   Original pair test 36f910: interaction enabled = +0x38 bit 2, area centre
   +0x90 / radius +0x9c, tag masks +0x108 and required interactor flags
   +0x10c. Flag bit 0 is the cursor Interactor's action flag, which the cursor
   root (4a183c) copies from the native Confirm game action; 36fbec then calls
   the interaction's own OnAction (vtable +0x68). Only interactions requiring
   that flag (chests, switches, challenges...) are click targets. The pointer
   walks the cursor there with the normal exploration move and, once the
   game's own pair state (pool 0x317a380, per-interaction list head +0x3e)
   reports the cursor's Interactor in range, raises the same Confirm action
   the combat pointer uses. */
typedef struct {uint8_t *interaction;unsigned frames;int walking;} MarioInteractPointer;
static MarioInteractPointer mario_interact_pointer;
static uint8_t **mario_interactions(int *count){
 uint8_t **slot=*(uint8_t ***)(mario_mouse_base+0x3178e08);
 uint8_t *manager=slot?*slot:NULL;
 *count=0;
 if(!manager)return NULL;
 int n=*(int32_t *)(manager+0x80);
 uint8_t **items=*(uint8_t ***)(manager+0x78);
 if(!items||n<1||n>65536)return NULL;
 *count=n;return items;
}
static int mario_interaction_wants_action(uint8_t *o){
 return o&&(o[0x38]&4)&&(*(uint32_t *)(o+0x10c)&1);
}
static int mario_interaction_alive(uint8_t *target){
 int n;uint8_t **items=mario_interactions(&n);
 for(int i=0;items&&i<n;i++)if(items[i]==target)return mario_interaction_wants_action(target);
 return 0;
}
/* Returns the interactor the game currently reports in range of this
   interaction (pair state byte 0), or NULL. */
static uint8_t *mario_interaction_in_range(uint8_t *o){
 uint8_t *pool=*(uint8_t **)(mario_mouse_base+0x317a380);
 if(!pool)return NULL;
 uint8_t *entries=*(uint8_t **)(pool+8);
 uint16_t *next=*(uint16_t **)(pool+0x10);
 if(!entries||!next)return NULL;
 unsigned index=*(uint16_t *)(o+0x3e);
 for(unsigned guard=0;index!=0xffff&&guard<256;guard++){
  uint8_t *pair=entries+index*16;
  if(pair[8]&&*(uint8_t **)pair)return *(uint8_t **)pair;
  index=next[index];
 }
 return NULL;
}
static uint8_t *mario_interaction_pick(void){
 MarioScreenRay ray;
 if(!mario_screen_ray(mario_mouse_frame.x/1280.f,mario_mouse_frame.y/720.f,&ray))return NULL;
 float length=sqrtf(ray.direction[0]*ray.direction[0]+ray.direction[1]*ray.direction[1]+ray.direction[2]*ray.direction[2]);
 if(!(length>1e-6f))return NULL;
 float dir[3];for(unsigned k=0;k<3;k++)dir[k]=ray.direction[k]/length;
 /* Nearest visible surface on the same ray (any slope). */
 float surface[3],occluder=1e30f;
 if(mario_world_pick(surface,0)){
  float d2=0;for(unsigned k=0;k<3;k++){float q=surface[k]-ray.origin[k];d2+=q*q;}
  occluder=sqrtf(d2);
 }
 int n;uint8_t **items=mario_interactions(&n);
 uint8_t *best=NULL;float nearest=1e30f;
 for(int i=0;items&&i<n;i++){
  uint8_t *o=items[i];
  if(!mario_interaction_wants_action(o))continue;
  const float *c=(const float *)(o+0x90);
  float r=c[3];
  if(!isfinite(c[0])||!isfinite(c[1])||!isfinite(c[2])||!(r>0.f)||r>20.f)continue;
  /* The interaction area can be much larger than the object (viewpoints,
     white rabbids): a click on open ground inside it is a walk, not a
     press of the action button, so only the object's own core counts. */
  r=fminf(r,2.5f);
  float t=0;for(unsigned k=0;k<3;k++)t+=(c[k]-ray.origin[k])*dir[k];
  if(t<=0)continue;
  float d2=0;for(unsigned k=0;k<3;k++){float q=ray.origin[k]+t*dir[k]-c[k];d2+=q*q;}
  if(d2>r*r)continue;
  float enter=t-sqrtf(r*r-d2);
  /* The object's own collision usually is the reported surface; anything
     clearly in front of the whole area hides it. */
  if(enter>occluder+r*.5f||enter>=nearest)continue;
  nearest=enter;best=o;
 }
 if(best){
  const float *c=(const float *)(best+0x90);
  fprintf(stderr,"[mario-interact] click picked %s centre %.2f,%.2f,%.2f r %.2f distance %.2f occluder %.2f\n",mario_rtti_name(best),c[0],c[1],c[2],c[3],nearest,occluder);
 }
 return best;
}
static void mario_interaction_point_tick(void){
 MarioInteractPointer *s=&mario_interact_pointer;
 if(!s->interaction)return;
 if(!mario_interaction_alive(s->interaction)){
  fprintf(stderr,"[mario-interact] target no longer accepts action; dropped\n");
  s->interaction=NULL;return;
 }
 uint8_t *interactor=mario_interaction_in_range(s->interaction);
 if(interactor){
  if(!mario_pointer_can_act(0x3186ba0))return;
  mario_point_target_active=0;
  uint8_t *actions=mario_pointer_actions();
  if(actions)((void(*)(uint8_t *,void *))(mario_mouse_base+0x1abfd0))(actions,*(void **)(mario_mouse_base+0x317ab18));
  fprintf(stderr,"[mario-interact] in range of interactor %p flags %x/%x; native Confirm raised for %s\n",(void *)interactor,*(uint32_t *)(interactor+0xb0),*(uint32_t *)(interactor+0xb4),mario_rtti_name(s->interaction));
  s->interaction=NULL;return;
 }
 if(!mario_point_target_active&&++s->frames>45){
  fprintf(stderr,"[mario-interact] walk ended out of range; dropped\n");
  s->interaction=NULL;
 }
}
/* A press that arrives while the exploration mode is ticking but does not
   yet accept movement (its own input/CanMove gates, e.g. the first frames
   after a load or cinematic) is kept briefly instead of being lost, and is
   applied at the clicked screen point as soon as the same gates pass. It
   never survives the mode becoming inactive (menu, cinematic, battle). */
typedef struct {int active;float x,y;double at;} MarioPendingClick;
static MarioPendingClick mario_pending_click;
/* Only the start of an exploration phase may queue a click; later presses
   while movement is refused (pause, dialog) are dropped as before. */
static double mario_point_active_since;
static int mario_exploration_point_update(uint8_t *mode,void *frame){
 struct timespec now;clock_gettime(CLOCK_MONOTONIC,&now);
 double seconds=now.tv_sec+now.tv_nsec*1e-9;
 /* This mode is not ticked while a cinematic, battle or menu owns input.
    Never resume an old walk command when that mode becomes active again. */
 if(seconds-mario_exploration_last_update>.25||!mario_mouse_frame.active){
  if(mario_point_target_active)fprintf(stderr,"[mario-point] target cancelled after inactive exploration\n");
  mario_point_target_active=0;mario_point_buttons=mario_mouse_frame.buttons;
  mario_interact_pointer.interaction=NULL;mario_pending_click.active=0;
  mario_point_active_since=seconds;
 }
 mario_exploration_last_update=seconds;
 uint32_t buttons=mario_mouse_frame.active?mario_mouse_frame.buttons:0;
 int click=(buttons&1)&&!(mario_point_buttons&1);mario_point_buttons=buttons;
 if(click)mario_pending_click=(MarioPendingClick){1,mario_mouse_frame.x,mario_mouse_frame.y,seconds};
 int ready=((int(*)(uint8_t *))(mario_mouse_base+0x67ebc4))(mode);
#if MARIO_POINT_DIAG
 if(click)fprintf(stderr,"[mario-diag] click ready %d can_act %d owner %d\n",ready,mario_pointer_can_act(0x3186ba0),mario_point_owner==mode);
#endif
 if(mario_pending_click.active&&seconds-mario_pending_click.at>.75){
  fprintf(stderr,"[mario-point] queued click expired; exploration did not accept movement\n");
  mario_pending_click.active=0;
 }
 int may_queue=mario_point_owner!=mode||seconds-mario_point_active_since<2.0;
 if(!ready){
  if(click&&!may_queue)mario_pending_click.active=0;
  if(click)fprintf(stderr,may_queue?"[mario-point] click queued until exploration accepts movement\n":"[mario-point] click ignored; exploration does not accept movement\n");
  mario_point_target_active=0;return 0;
 }
 if(mario_point_owner!=mode){mario_point_owner=mode;mario_point_target_active=0;mario_point_active_since=seconds;fprintf(stderr,"[mario-point] native exploration active\n");}
 int pending=mario_pending_click.active;
 int can_move=!(pending||mario_point_target_active)||mario_pointer_can_act(0x3186ba0);
 if(!can_move){
  if(click&&!may_queue)mario_pending_click.active=0;
  if(click)fprintf(stderr,may_queue?"[mario-point] click queued until exploration accepts movement\n":"[mario-point] click ignored; exploration does not accept movement\n");
  mario_point_target_active=0;
 }
 if(pending&&can_move){
  mario_pending_click.active=0;
  if(seconds-mario_pending_click.at>1e-3)fprintf(stderr,"[mario-point] queued click applied after %.2f s\n",seconds-mario_pending_click.at);
  /* Pick at the point that was clicked, not where the cursor is now. */
  float cursor_x=mario_mouse_frame.x,cursor_y=mario_mouse_frame.y;
  mario_mouse_frame.x=mario_pending_click.x;mario_mouse_frame.y=mario_pending_click.y;
  mario_interact_pointer.interaction=mario_interaction_pick();
  mario_interact_pointer.frames=0;
  if(mario_interact_pointer.interaction){
   memcpy(mario_point_target,mario_interact_pointer.interaction+0x90,12);
   mario_point_target_active=1;
  }else{
   mario_point_target_active=mario_world_pick(mario_point_target,1);
   if(!mario_point_target_active)fprintf(stderr,"[mario-point] click hit no walkable ground; ignored\n");
  }
  mario_mouse_frame.x=cursor_x;mario_mouse_frame.y=cursor_y;
  mario_point_stalled=0;mario_point_last_distance=1e30f;
 }
 float *raw=(float *)(mode+0x10);
 if(raw[0]*raw[0]+raw[1]*raw[1]>.01f){
  if(mario_point_target_active)fprintf(stderr,"[mario-point] target cancelled by native movement input\n");
  mario_point_target_active=0;
  mario_interact_pointer.interaction=NULL;mario_pending_click.active=0;
 }
 mario_interaction_point_tick();
 if(mario_point_target_active){
  float *position=(float *)(*(uint8_t **)(mode+8)+0x30);
  float dx=mario_point_target[0]-position[0],dz=mario_point_target[2]-position[2],distance=hypotf(dx,dz);
  if(distance<.12f||!isfinite(distance)){mario_point_target_active=0;fprintf(stderr,"[mario-point] target arrived distance %.3f\n",distance);}
  else {
   if(distance>=mario_point_last_distance-.001f)mario_point_stalled++;else mario_point_stalled=0;
   mario_point_last_distance=distance;
   if(mario_point_stalled>60){mario_point_target_active=0;fprintf(stderr,"[mario-point] target blocked; stopped\n");}
   else {
    float x=dx/distance,z=dz/distance;
    raw[0]=x;raw[1]=z;
    memcpy(mode+0x18,raw,8);memcpy(mode+0x20,raw,8);mode[0x2c]=1;
    if((mario_point_tick++%30)==0)fprintf(stderr,"[mario-point] walk position %.3f,%.3f,%.3f target distance %.3f\n",position[0],position[1],position[2],distance);
   }
  }
 }
 uint8_t *parameters=*(uint8_t **)(mode+0x158);
 ((void(*)(uint8_t *,uint8_t *))(mario_mouse_base+0x67fabc))(mode,parameters+8);
 ((void(*)(uint8_t *,uint8_t *))(mario_mouse_base+0x67fcc4))(mode,parameters+0x1a8);
 ((void(*)(uint8_t *,void *))(mario_mouse_base+0x4a7aac))(mode,frame);
 return 1;
}
/* Combat selection moves only the native cursor. The original set-matrix
   method resolves the grid/entity and emits selection notifications. The
   character's path, range and action validation remain in the game. */
/* The combat camera follows the native cursor, so after a hover the view
   pans while the mouse stays still. A click at the hovered position must act
   on the cell chosen under the view the pointer was aimed with (the one the
   native cursor highlights), not re-pick through the panned camera. */
/* Team jump is the game's two-stage Confirm: the first Confirm on an ally
   adds the jump step (path type 9) and the game itself moves the cursor to a
   default landing cell; a second Confirm lands there. During that stage the
   ally's own cell is not a landing cell (the set-matrix method clamps any
   invalid point back onto it), so a click on the ally confirms the landing
   cell the game currently shows, and a pointer over an invalid cell keeps
   that landing cursor instead of dragging it onto the ally. */
typedef struct {uint8_t *owner;uint64_t serial;uint32_t buttons;float x,y;int pending_cell;unsigned pending_ticks;int hover_cell;int jump_cell;int landing_valid;_Alignas(16) float landing[16];} MarioCombatPointer;
static MarioCombatPointer mario_combat_pointer={.pending_cell=-1,.hover_cell=-1,.jump_cell=-1};
static int mario_player_last_step(uint8_t *player){
 uint8_t *owner=*(uint8_t **)(player+0x7e0);
 uint8_t *timeline=owner?*(uint8_t **)(owner+0x30):NULL;
 uint8_t *path=timeline?*(uint8_t **)(timeline+0x18):NULL;
 if(!path)return -1;
 int count=*(int *)(path+0x58);uint8_t *steps=*(uint8_t **)(path+0x50);
 return count>0&&count<4096&&steps?*(int *)(steps+(count-1)*0xc0):-1;
}
static int mario_combat_point_update(uint8_t *mode,void *frame){
 mario_point_target_active=0;
 MarioCombatPointer *s=&mario_combat_pointer;
 if(s->owner!=mode){s->owner=mode;s->serial=mario_mouse_frame.serial;s->buttons=mario_mouse_frame.buttons;s->x=mario_mouse_frame.x;s->y=mario_mouse_frame.y;s->pending_cell=-1;s->hover_cell=-1;s->jump_cell=-1;s->landing_valid=0;fprintf(stderr,"[mario-point] native combat active\n");}
 if(s->serial!=mario_mouse_frame.serial){
  uint32_t buttons=mario_mouse_frame.active?mario_mouse_frame.buttons:0;
  int click=(buttons&1)&&!(s->buttons&1);
  int moved=fabsf(s->x-mario_mouse_frame.x)>.01f||fabsf(s->y-mario_mouse_frame.y)>.01f;
  s->x=mario_mouse_frame.x;s->y=mario_mouse_frame.y;
  s->serial=mario_mouse_frame.serial;s->buttons=buttons;
  if(mario_mouse_frame.active&&!(buttons&2)&&mario_pointer_can_act(0x3186ba0)){
   if(click&&!moved&&s->hover_cell>=0&&*(int *)(mode+0x1ec)==s->hover_cell){
    s->pending_cell=s->hover_cell;s->pending_ticks=0;
    fprintf(stderr,"[mario-point] combat click on hovered cell %d\n",s->hover_cell);
   }else if(moved||click){
   float point[3];
   if(mario_world_pick(point,0)){
    uint8_t *grid=*(uint8_t **)(mode+0x200);
    int cell=grid?((int(*)(uint8_t *,float *))(mario_mouse_base+0x454274))(grid,point):-1;
    if(cell>=0&&s->jump_cell>=0&&cell==s->jump_cell){
     /* Team-jump landing stage, pointer on the ally: keep the game's
        landing cursor; a click confirms it like the pad's second A. */
     s->hover_cell=*(int *)(mode+0x1ec);
     s->pending_cell=click&&s->hover_cell!=s->jump_cell?s->hover_cell:-1;s->pending_ticks=0;
     if(click)fprintf(stderr,"[mario-point] team jump click on ally %d confirms landing %d\n",s->jump_cell,s->hover_cell);
    }else if(cell>=0){
     _Alignas(16) float matrix[16];memcpy(matrix,*(void **)(mode+8),sizeof matrix);memcpy(matrix+12,point,12);
     ((void(*)(uint8_t *,float *))(mario_mouse_base+0x4a396c))(mode,matrix);
     if(s->jump_cell>=0&&*(int *)(mode+0x1ec)==s->jump_cell&&s->landing_valid){
      /* Outside the jump range: the native method clamped onto the ally;
         put the cursor back on the last landing cell the game showed. */
      ((void(*)(uint8_t *,float *))(mario_mouse_base+0x4a396c))(mode,s->landing);
      fprintf(stderr,"[mario-point] team jump point %d outside landing range; landing %d kept\n",cell,*(int *)(mode+0x1ec));
      s->hover_cell=*(int *)(mode+0x1ec);s->pending_cell=-1;
     }else {
     fprintf(stderr,"[mario-point] combat selection cell %d resolved %d click %d\n",cell,*(int *)(mode+0x1ec),click);
     s->pending_cell=click?*(int *)(mode+0x1ec):-1;s->pending_ticks=0;
     s->hover_cell=*(int *)(mode+0x1ec);
     }
    }else s->pending_cell=s->hover_cell=-1;
   }else s->pending_cell=s->hover_cell=-1;
   }
  }else s->pending_cell=s->hover_cell=-1;
 }
 int ready=((int(*)(uint8_t *,void *))(mario_mouse_base+0x4a34f0))(mode,frame);
 if(s->jump_cell>=0&&*(int *)(mode+0x1ec)>=0&&*(int *)(mode+0x1ec)!=s->jump_cell){memcpy(s->landing,*(void **)(mode+8),sizeof s->landing);s->landing_valid=1;}
 if(s->pending_cell>=0){
  float *raw=(float *)(mode+0x10);
  if(!ready||!mario_pointer_can_act(0x3186ba0)||raw[0]*raw[0]+raw[1]*raw[1]>.01f||++s->pending_ticks>120)s->pending_cell=-1;
  /* +22c is the cell emitted to the native path preview. +1f0 belongs to
     keyboard cursor animation and need not follow an external SetMatrix.
     Confirm is delivered by HumanPlayer immediately before its action read. */
 }
 return ready;
}
/* Weapon aiming uses the physics query's native Game::Actor::Entity, matched
   against the existing allowed targets, plus each target's own scene-graph
   world bounds for collision-less parts (head/ears). No fixed screen boxes,
   approximate body dimensions or cycling through previous/next targets. */
typedef struct {uint8_t *player;uint64_t serial;uint32_t buttons;int mode;} MarioAimPointer;
static MarioAimPointer mario_aim_pointer;
static int mario_aim_pick(uint8_t *targets){
 float position[3];uint8_t *entity=NULL;int picked=-1;
 mario_world_pick_entity(position,0,&entity,targets,&picked);
 return picked;
}
static void mario_aim_select(uint8_t *player,uint8_t *selector,int index,int count,int focus){
 int old=*(int *)(selector+0x10);
 if(old==index){
  if(focus){
   ((void(*)(uint8_t *))(mario_mouse_base+0x39a860))(player);
   ((void(*)(uint8_t *,uint8_t *))(mario_mouse_base+0x39b174))(player+0x6a0,player);
  }
  return;
 }
 _Alignas(16) uint8_t refs[0x120]={0};
 *(void **)refs=refs+0x18;*(uint32_t *)(refs+0xc)=0x80000020u;*(uint32_t *)(refs+0x10)=32;
 uint8_t *fighter=((uint8_t *(*)(uint8_t *))(mario_mouse_base+0x39683c))(player);
 if(old>=0&&old<count)((int(*)(uint8_t *,uint8_t *,void *))(mario_mouse_base+0x3a2374))(selector,fighter,refs);
 ((void(*)(uint8_t *,void *))(mario_mouse_base+0x39d7e0))(player,refs);
 *(int *)(selector+0x10)=index;
 ((void(*)(uint8_t *,void *))(mario_mouse_base+0x39d8a0))(player,refs);
 /* Hover changes the native selection/UI without moving the camera anchors.
    A click refreshes those anchors before the original attack runs. */
 if(focus)((void(*)(uint8_t *))(mario_mouse_base+0x39a860))(player);
 ((void(*)(uint8_t *,uint8_t *))(mario_mouse_base+0x39b174))(player+0x6a0,player);
 void *array=*(void **)refs;
 if(array&&(array!=refs+0x18||!(*(uint32_t *)(refs+0xc)&0x80000000u)))((void(*)(void *))(mario_mouse_base+0x20c))(array);
 fprintf(stderr,"[mario-point] aim target selected directly %d -> %d\n",old,index);
}
static void mario_human_point_input(uint8_t *player){
 MarioAimPointer *s=&mario_aim_pointer;
 int mode=*(int *)(player+0x694);
 mario_point_target_active=0;
 if(s->player!=player){s->player=player;s->serial=mario_mouse_frame.serial;s->buttons=mario_mouse_frame.buttons;s->mode=-1;}
 if(s->mode!=mode){fprintf(stderr,"[mario-point] human input mode %d\n",mode);s->mode=mode;}
 MarioCombatPointer *combat=&mario_combat_pointer;
 if(combat->pending_cell>=0){
  if(mode!=0||!mario_mouse_frame.active||!combat->owner||!mario_pointer_can_act(0x3186ba0))combat->pending_cell=-1;
  else if(*(int *)(combat->owner+0x22c)==combat->pending_cell){
   uint8_t *actions=mario_pointer_actions();
   if(actions)((void(*)(uint8_t *,void *))(mario_mouse_base+0x1abfd0))(actions,*(void **)(mario_mouse_base+0x317ab18));
   fprintf(stderr,"[mario-point] combat point activated cell %d\n",combat->pending_cell);
   combat->pending_cell=-1;
  }
 }
 if(s->serial!=mario_mouse_frame.serial){
  uint32_t buttons=mario_mouse_frame.active?mario_mouse_frame.buttons:0;
  int click=(buttons&1)&&!(s->buttons&1);
  s->serial=mario_mouse_frame.serial;s->buttons=buttons;
  if(mode==1&&mario_mouse_frame.active&&!(buttons&2)&&mario_pointer_can_act(0x3186ba0)){
   uint8_t *selector=((uint8_t *(*)(uint8_t *))(mario_mouse_base+0x39d6fc))(player);
   uint8_t *targets=selector?((uint8_t *(*)(uint8_t *))(mario_mouse_base+0x3a2298))(selector):NULL;
   int picked=targets?mario_aim_pick(targets):-1;
   if(picked>=0){
    mario_aim_select(player,selector,picked,*(int *)(targets+0x18),click);
    if(click){
     uint8_t *actions=mario_pointer_actions();
     if(actions)((void(*)(uint8_t *,void *))(mario_mouse_base+0x1abfd0))(actions,*(void **)(mario_mouse_base+0x317ab18));
     fprintf(stderr,"[mario-point] aim point activated target %d\n",picked);
    }
   }else if(click)fprintf(stderr,"[mario-point] aim click outside native targets ignored\n");
  }
 }
 int step_before=mario_player_last_step(player),cursor_before=combat->owner?*(int *)(combat->owner+0x1ec):-1;
 ((void(*)(uint8_t *))(mario_mouse_base+0x39c350))(player);
 int step_after=mario_player_last_step(player);
 if(*(int *)(player+0x694)!=0||step_after!=9){if(combat->jump_cell>=0)fprintf(stderr,"[mario-point] team jump stage ended\n");combat->jump_cell=-1;combat->landing_valid=0;}
 else if(step_before!=9&&combat->jump_cell<0&&cursor_before>=0){combat->jump_cell=cursor_before;combat->landing_valid=0;fprintf(stderr,"[mario-point] team jump stage from ally cell %d\n",cursor_before);}
}
typedef struct {uint8_t *input,*camera;uint64_t serial;float x,y,vertical_drag;uint32_t buttons;} MarioPointerCamera;
static MarioPointerCamera mario_pointer_cameras[16];
static void mario_pointer_camera_update(uint8_t *input,void *frame,int x_inverted,int y_inverted,uint64_t original){
 ((void(*)(uint8_t *,void *,int,int))(mario_mouse_base+original))(input,frame,x_inverted,y_inverted);
 uint8_t *camera=*(uint8_t **)(input+0x30);if(!camera)return;
 MarioPointerCamera *state=NULL;
 for(unsigned i=0;i<16;i++)if(mario_pointer_cameras[i].input==input){state=&mario_pointer_cameras[i];break;}
 if(!state)for(unsigned i=0;i<16;i++)if(!mario_pointer_cameras[i].input){state=&mario_pointer_cameras[i];state->input=input;state->camera=camera;state->serial=mario_mouse_frame.serial;state->x=mario_mouse_frame.x;state->y=mario_mouse_frame.y;fprintf(stderr,"[mario-point] native camera input +%llx\n",(unsigned long long)original);
#if MARIO_POINT_DIAG
fprintf(stderr,"[mario-diag] camera vt +%llx preset %d count %d input vt +%llx\n",(unsigned long long)(*(uintptr_t *)camera-(uintptr_t)mario_mouse_base),*(int *)(camera+0x194),*(int *)(camera+0x1b8),(unsigned long long)(*(uintptr_t *)input-(uintptr_t)mario_mouse_base));
#endif
break;}
 if(!state||state->serial==mario_mouse_frame.serial)return;
 float dx=mario_mouse_frame.x-state->x,dy=mario_mouse_frame.y-state->y;
 int drag=(state->buttons&2)&&(mario_mouse_frame.buttons&2)&&mario_mouse_frame.active;
 state->serial=mario_mouse_frame.serial;state->x=mario_mouse_frame.x;state->y=mario_mouse_frame.y;state->buttons=mario_mouse_frame.buttons;
 if(!drag){state->vertical_drag=0;return;}
 if((fabsf(dx)>.01f||fabsf(dy)>.01f)&&mario_pointer_can_act(0x3186bb0)){
  uint8_t *clock_slot=*(uint8_t **)(mario_mouse_base+0x3178ba0);
  uint8_t *clock=clock_slot?*(uint8_t **)clock_slot:NULL;
  if(!clock||!*(uint64_t *)(clock+0x28))return;
  float *yaw=(float *)(camera+0x19c),old=*yaw;
  if(isfinite(old)){
   /* The game stores FollowCamera angles in degrees (native wrap = 360). */
   float delta=dx*.22f*(x_inverted?-1.f:1.f);
   /* The exploration subclass constrains rotation around the follow target.
      Use its native limit calculation, rather than bypassing its bounds. */
   if(*(uintptr_t *)input==(uintptr_t)(mario_mouse_base+0x2eb4308))
    delta=((float(*)(uint8_t *,float))(mario_mouse_base+0x677df8))(input,delta);
   float angle=fmodf(old+delta+360.f,360.f);
   /* StepRotation keeps its own start/current/target angles. Updating the
      camera alone is overwritten on its next tick; use its native setter. */
   if(original==0x75ddf4)((void(*)(uint8_t *,float))(mario_mouse_base+0x75e554))(input,angle);
   ((void(*)(uint8_t *,float))(mario_mouse_base+0x676d48))(camera,angle);
   fprintf(stderr,"[mario-point] camera yaw %.3f -> %.3f from dx %.1f delta %.3f\n",old,*yaw,dx,delta);
   /* Vertical look is a bounded preset change in the original camera. */
   state->vertical_drag+=dy*(y_inverted?-1.f:1.f);
   if(fabsf(state->vertical_drag)>=40.f){
    int previous=*(int *)(camera+0x194);
    ((void(*)(uint8_t *))(mario_mouse_base+(state->vertical_drag<0?0x6772c4:0x6772d4)))(camera);
    fprintf(stderr,"[mario-point] camera preset %d -> %d\n",previous,*(int *)(camera+0x194));
    state->vertical_drag=0;
   }
  }
 }
}
static void mario_pointer_follow_camera(uint8_t *s,void *f,int x,int y){mario_pointer_camera_update(s,f,x,y,0x75c7fc);}
static void mario_pointer_step_camera(uint8_t *s,void *f,int x,int y){mario_pointer_camera_update(s,f,x,y,0x75ddf4);}
static void mario_install_point_input(Module *m){
 const char *e=getenv("TOTK_MARIO_POINT_INPUT");if(!e||!atoi(e)||!mario_pc_keyboard_enabled)return;
 const uint64_t slots[]={0x2e696d8+5*8,0x2ed9e98+8*8,0x2ed9ff0+8*8,0x2eb4308+8*8,0x2e69548+5*8,0x2e55ef8+54*8};
 const uint64_t originals[]={0x4a7a4c,0x75c7fc,0x75ddf4,0x75c7fc,0x4a34f0,0x39c350};
 void *functions[]={(void *)mario_exploration_point_update,(void *)mario_pointer_follow_camera,(void *)mario_pointer_step_camera,(void *)mario_pointer_follow_camera,(void *)mario_combat_point_update,(void *)mario_human_point_input};
 const char *names[]={"Mario::Cursor::PointMovement","Mario::Camera::PointerFreeRotation","Mario::Camera::PointerStepRotation","Mario::Camera::PointerLimitedRotation","Mario::Cursor::CombatPointSelection","Mario::HumanPlayer::AimPointInput"};
 for(unsigned i=0;i<6;i++){
  uintptr_t *slot=(uintptr_t *)(m->base+slots[i]);
  if(*slot!=(uintptr_t)(m->base+originals[i]))runtime_fail("Mario point-input vtable signature mismatch");
  *slot=(uintptr_t)runtime_hle_wrap_named(functions[i],names[i]);
 }
 fprintf(stderr,"[mario-point] experimental world picking/movement and native camera hooks installed\n");
}
