#ifndef TOTK_MARIO_POINTER_IMAGE_H
#define TOTK_MARIO_POINTER_IMAGE_H
#include <CoreGraphics/CoreGraphics.h>
#include "mario_pointer.h"

static int mario_pointer_image_screen(CGImageRef image){
 if(!image)return MARIO_DETAIL;
 double w=CGImageGetWidth(image),h=CGImageGetHeight(image),cw=w,ch=h;
 if(w/h>16.0/9.0)cw=h*16.0/9.0;else ch=w*9.0/16.0;
 CGImageRef crop=CGImageCreateWithImageInRect(image,CGRectMake((w-cw)/2,(h-ch)/2,cw,ch));
 unsigned char rgba[160*90*4]={0};
 CGColorSpaceRef colors=CGColorSpaceCreateDeviceRGB();
 CGContextRef context=CGBitmapContextCreate(rgba,160,90,8,160*4,colors,kCGImageAlphaPremultipliedLast|kCGBitmapByteOrder32Big);
 if(context&&crop)CGContextDrawImage(context,CGRectMake(0,0,160,90),crop);
 int screen=mario_pointer_screen(rgba);
 if(context)CGContextRelease(context);
 CGColorSpaceRelease(colors);
 if(crop)CGImageRelease(crop);
 return screen;
}
#endif
