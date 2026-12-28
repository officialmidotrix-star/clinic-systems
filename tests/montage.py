import sys
from PIL import Image
d=sys.argv[1]; w=[('desktop-chat',960,600),('mobile-chat',390,780),('mobile-list',390,780),('desktop-login',640,400)]
o=Image.new('RGB',(1770,1090),(255,255,255)); pos=[(0,0),(970,0),(1370,0),(0,610)]
for (n,a,b),p in zip(w,pos): o.paste(Image.open(f'{d}/{n}.png').resize((a,b)),p)
o.save(f'{d}/all.png')
