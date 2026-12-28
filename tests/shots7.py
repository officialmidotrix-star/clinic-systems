import sys, io, base64, subprocess
from PIL import Image, ImageDraw
from playwright.sync_api import sync_playwright
B='http://127.0.0.1:3100'; out=sys.argv[1]
im=Image.new('RGBA',(160,160),(0,0,0,0)); d=ImageDraw.Draw(im); d.rounded_rectangle((0,0,159,159),40,fill='#b45309'); d.ellipse((38,38,122,122),fill='white'); d.ellipse((62,62,98,98),fill='#b45309')
buf=io.BytesIO(); im.save(buf,'PNG'); uri='data:image/png;base64,'+base64.b64encode(buf.getvalue()).decode()
subprocess.run(['psql','-q','-d','clinic_demo','-v',f'u={uri}'],input="UPDATE settings SET value = value || jsonb_build_object('logo', :'u', 'color', '#b45309') WHERE key='clinic';",text=True,check=True)
with sync_playwright() as s:
    b=s.chromium.launch()
    for n,w,h in [('desktop',1280,800),('mobile',390,780)]:
        p=b.new_page(viewport={'width':w,'height':h}); p.goto(B+'/login'); p.wait_for_selector('img[src="/logo"]'); p.screenshot(path=f'{out}/{n}-login.png')
        p.fill('[name=email]','manager@demo.test'); p.fill('[name=password]','demo-only-password'); p.click('button'); p.wait_for_url('**/inbox**'); p.goto(B+'/'); p.wait_for_selector('[data-alert]'); p.screenshot(path=f'{out}/{n}-home.png')
        print(n,'side-scroll',p.evaluate('document.documentElement.scrollWidth')>w, 'theme',p.get_attribute('html','data-theme'))
    d=b.new_context(viewport={'width':1280,'height':800}); d.add_cookies([{'name':'theme','value':'dark','url':B}]); q=d.new_page(); q.goto(B+'/login'); q.fill('[name=email]','manager@demo.test'); q.fill('[name=password]','demo-only-password'); q.click('button'); q.wait_for_url('**/inbox**'); q.goto(B+'/'); q.wait_for_selector('[data-alert]'); q.screenshot(path=f'{out}/desktop-home-dark.png')
    b.close()
