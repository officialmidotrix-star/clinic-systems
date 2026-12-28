import sys
from playwright.sync_api import sync_playwright
B='http://127.0.0.1:3100'; out=sys.argv[1]
with sync_playwright() as s:
    b=s.chromium.launch()
    for name,w,h in [('desktop',1280,800),('mobile',390,780)]:
        p=b.new_page(viewport={'width':w,'height':h},color_scheme='dark')
        p.goto(B+'/login'); p.screenshot(path=f'{out}/{name}-login.png')
        p.fill('[name=email]','reception@demo.test'); p.fill('[name=password]','demo-only-password'); p.click('button'); p.wait_for_url('**/inbox**'); p.wait_for_selector('nav li')
        p.screenshot(path=f'{out}/{name}-list.png')
        p.goto(B+'/inbox?id=1'); p.wait_for_load_state('networkidle'); p.screenshot(path=f'{out}/{name}-chat.png')
        p.goto(B+'/appointments'); p.wait_for_selector('article'); p.screenshot(path=f'{out}/{name}-appts.png')
        print(name,'side-scroll', p.evaluate('document.documentElement.scrollWidth')>w)
    b.close()
