#include "RemoteWire.h"
#include "stm_remote_wire.h"
void rw_commit(const uint8_t*n,const uint8_t*h,const uint8_t*g,unsigned b,unsigned i,int s,uint8_t*o){sr_commit(n,h,g,b,i,s,o);}
void rw_salt(const uint8_t*h,const uint8_t*g,const uint8_t*n,const uint8_t*m,uint8_t*o){sr_salt(h,g,n,m,o);}
void rw_keys(const uint8_t*s,const uint8_t*t,uint8_t*o){sr_keys(s,t,o);}
void rw_confirm(const uint8_t*k,const uint8_t*p,size_t n,int h,uint8_t*o){sr_confirm(k,p,n,h,o);}
size_t rw_seal(const uint8_t*k,uint64_t s,const uint8_t*p,size_t n,uint8_t*o){return sr_seal(k,s,p,n,o);}
size_t rw_open(const uint8_t*k,uint64_t s,const uint8_t*p,size_t n,uint8_t*o){return sr_open(k,s,p,n,o);}
int rw_lan(const char*h){return sr_lan(h);}
