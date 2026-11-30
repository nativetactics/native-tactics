#include <stdint.h>
#include <stddef.h>
void rw_commit(const uint8_t*,const uint8_t*,const uint8_t*,unsigned,unsigned,int,uint8_t*);
void rw_salt(const uint8_t*,const uint8_t*,const uint8_t*,const uint8_t*,uint8_t*);
void rw_keys(const uint8_t*,const uint8_t*,uint8_t*);
void rw_confirm(const uint8_t*,const uint8_t*,size_t,int,uint8_t*);
size_t rw_seal(const uint8_t*,uint64_t,const uint8_t*,size_t,uint8_t*);
size_t rw_open(const uint8_t*,uint64_t,const uint8_t*,size_t,uint8_t*);
int rw_lan(const char*);
