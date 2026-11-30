/* Mario + Rabbids Switch menus read a controller, not a PC mouse. Translate
   pointer hits into controller presses only for this title. Coordinates are
   relative to the 16:9 picture, independent of window size and display scale. */
#ifndef TOTK_MARIO_POINTER_H
#define TOTK_MARIO_POINTER_H
enum { MARIO_LANGUAGE, MARIO_TITLE, MARIO_DETAIL };
typedef struct { unsigned code, delay_ms, hold_ms; } MarioPointerKey;

/* Recognize the menu's blue panels from a 160x90 RGBA copy of the presented
   picture. No language text, guessed highlight, or persisted screen state. */
static int mario_pointer_blue(const unsigned char *rgba,int x,int y){
 const unsigned char *p=rgba+4*(y*160+x);
 /* Panel edges blend over the moving castle: red may rise above 35 on a
    bright wall. The green/blue separation still distinguishes the panel. */
 return p[0]<75 && p[1]<135 && p[2]>130 && p[2]>p[1]+30;
}
static int mario_pointer_screen(const unsigned char *rgba){
 if(!rgba)return MARIO_DETAIL;
 const int language_y[]={46,73}; /* title-menu picker / first-boot picker */
 for(int i=0;i<2;i++){
  int y=language_y[i];
  if(mario_pointer_blue(rgba,32,y)&&mario_pointer_blue(rgba,48,y)&&
     mario_pointer_blue(rgba,120,y)&&mario_pointer_blue(rgba,136,y))return MARIO_LANGUAGE;
 }
 int rows=0,gaps=0;const int y[]={46,55,63,72,80},gap_y[]={53,61,69,77};
 for(int i=0;i<5;i++)rows+=mario_pointer_blue(rgba,152,y[i]);
 for(int i=0;i<4;i++)gaps+=mario_pointer_blue(rgba,152,gap_y[i]);
 return rows>=4&&gaps<=1?MARIO_TITLE:MARIO_DETAIL;
}

/* At most nine presses. Anchor a title-list selection at an end first, so a
   click works even after keyboard/controller navigation. No saved cursor state. */
static int mario_pointer_click(int screen, float x, float y, MarioPointerKey out[9]) {
    unsigned code = 38;
    if (y >= .92f && x < .40f) code = 40;
    else if (y >= .92f && x >= .80f) code = 38;
    else if (screen == MARIO_LANGUAGE) {
        if (y >= .40f && y < .90f && x >= .34f && x < .46f) code = 3;
        else if (y >= .40f && y < .90f && x >= .58f && x < .70f) code = 4;
    } else if (screen == MARIO_TITLE && x >= .52f && y >= .48f && y < .92f) {
        int row = y < .58f ? 0 : y < .675f ? 1 : y < .765f ? 2 : y < .855f ? 3 : 4;
        int count = 0;
        for (int i = 0; i < 4; i++) out[count++] = (MarioPointerKey){13, (unsigned)i * 200, 100};
        for (int i = 0; i < row; i++) out[count++] = (MarioPointerKey){1, (unsigned)(4 + i) * 200, 100};
        out[count++] = (MarioPointerKey){38, (unsigned)(4 + row) * 200 + 150, 140};
        return count;
    }
    out[0] = (MarioPointerKey){code, 0, 140};
    return 1;
}
#endif
