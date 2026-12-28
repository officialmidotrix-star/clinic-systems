import sys
from playwright.sync_api import sync_playwright
B='http://127.0.0.1:3100'; out=sys.argv[1]
with sync_playwright() as s:
    b=s.chromium.launch()
    for n,w,h in [('desktop',1280,800),('mobile',390,780)]:
        p=b.new_page(viewport={'width':w,'height':h},color_scheme='dark'); p.goto(B+'/login'); p.fill('[name=email]','manager@demo.test'); p.fill('[name=password]','demo-only-password'); p.click('button'); p.wait_for_url('**/inbox**')
        flags=[]
        for page,sel,name in [('/','[data-alert]','home'),('/data?t=reviews','article','reviews'),('/reports','text=أداء المصادر','reports'),('/settings','[data-k=rules]','settings')]:
            p.goto(B+page); p.wait_for_selector(sel); p.screenshot(path=f'{out}/{n}-{name}.png'); flags.append(p.evaluate('document.documentElement.scrollWidth')>w)
        print(n,'side-scroll',flags)
    b.close()
