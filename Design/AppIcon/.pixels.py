import ctypes as c
from pathlib import Path
lib=c.CDLL('/opt/homebrew/lib/libpng16.dylib')
class PNG(c.Structure):
    _fields_=[('opaque',c.c_void_p),('version',c.c_uint32),('width',c.c_uint32),('height',c.c_uint32),('format',c.c_uint32),('flags',c.c_uint32),('entries',c.c_uint32),('error',c.c_uint32),('message',c.c_char*64)]
def read(path):
    im=PNG(version=1)
    assert lib.png_image_begin_read_from_file(c.byref(im),bytes(Path(path))),im.message
    im.format=3
    buf=bytearray(im.width*im.height*4)
    assert lib.png_image_finish_read(c.byref(im),None,(c.c_ubyte*len(buf)).from_buffer(buf),0,None),im.message
    return im.width,im.height,buf
def save(path,w,h,buf):
    im=PNG(version=1,width=w,height=h,format=3)
    assert lib.png_image_write_to_file(c.byref(im),bytes(Path(path)),0,(c.c_ubyte*len(buf)).from_buffer(buf),0,None),im.message
