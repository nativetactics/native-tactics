/* Mac physical key positions -> Snowdrop keyboard channels (DirectInput scan
   codes, as specified in Mario's defaultbinding-en.juice). No text/IME input. */
#ifndef MARIO_PC_KEYS_H
#define MARIO_PC_KEYS_H
static const unsigned char mario_pc_scan[128]={
 [0]=30,[1]=31,[2]=32,[3]=33,[4]=35,[5]=34,[6]=44,[7]=45,[8]=46,[9]=47,
 [10]=86,[11]=48,[12]=16,[13]=17,[14]=18,[15]=19,[16]=21,[17]=20,
 [18]=2,[19]=3,[20]=4,[21]=5,[22]=7,[23]=6,[24]=13,[25]=10,[26]=8,[27]=12,[28]=9,[29]=11,
 [30]=27,[31]=24,[32]=22,[33]=26,[34]=23,[35]=25,[36]=28,[37]=38,[38]=36,[39]=40,[40]=37,
 [41]=39,[42]=43,[43]=51,[44]=53,[45]=49,[46]=50,[47]=52,[48]=15,[49]=57,[50]=41,[51]=14,[53]=1,
 [56]=42,[57]=58,[58]=56,[59]=29,[60]=54,[61]=184,[62]=157,
 [65]=83,[67]=55,[69]=78,[71]=69,[75]=181,[76]=156,[78]=74,[81]=141,[82]=82,[83]=79,[84]=80,
 [85]=81,[86]=75,[87]=76,[88]=77,[89]=71,[91]=72,[92]=73,
 [96]=63,[97]=64,[98]=65,[99]=61,[100]=66,[101]=67,[103]=87,[109]=68,[111]=88,
 [114]=210,[115]=199,[116]=201,[117]=211,[118]=62,[119]=207,[120]=60,[121]=209,[122]=59,
 [123]=203,[124]=205,[125]=208,[126]=200
};
/* Extra physical keys as aliases of the bound ones, before the game reads its keyboard channels. The game keeps
   one pad and one keyboard combo per input action (a second keyboard binding erases the pad's, 0x2a9cc), so these keys
   cannot be game bindings. Physical Mac key codes only: RU, EN and any layout behave the same. Each alias ORs into the
   target channel, so a real key and its alias held together stay one held key until both are up.
     arrows -> W A S D (left stick)       Q -> Tab (L1, next hero)      E -> Shift+Tab (R1, previous hero)
     O -> R (Square)                       End -> Backspace (Triangle)   V -> 4 (D-pad right, the vanilla alt kept in Test19)
   E holds the Shift channel down while it is held (the binding is Shift+Tab); Q holds it up so Q stays L1 even with Shift. */
enum { MARIO_PC_SHIFT_CHANNEL = 0xf0 };
static const struct { unsigned char mac, scan; signed char shift; const char *name; } mario_pc_alias[] = {
 {126, 17, 0, "Up->W"}, {123, 30, 0, "Left->A"}, {125, 31, 0, "Down->S"}, {124, 32, 0, "Right->D"},
 {12, 15, -1, "Q->Tab"}, {14, 15, 1, "E->Shift+Tab"}, {31, 19, 0, "O->R"}, {119, 14, 0, "End->Backspace"}, {9, 5, 0, "V->4"},
};
/* values: the game's 256 keyboard channels, already filled from the real keys and modifiers. Returns a bit per alias held. */
static unsigned mario_pc_apply_aliases(const unsigned char keys[128], float values[256]) {
    unsigned held = 0; int shift_on = 0, shift_off = 0;
    for (unsigned i = 0; i < sizeof mario_pc_alias / sizeof *mario_pc_alias; i++) {
        if (!keys[mario_pc_alias[i].mac]) continue;
        held |= 1u << i; values[mario_pc_alias[i].scan] = 1;
        if (mario_pc_alias[i].shift > 0) shift_on = 1; else if (mario_pc_alias[i].shift < 0) shift_off = 1;
    }
    if (shift_on) values[MARIO_PC_SHIFT_CHANNEL] = 1;        /* E wins over Q when both are held: Shift+Tab */
    else if (shift_off) values[MARIO_PC_SHIFT_CHANNEL] = 0;
    return held;
}
#endif
