import sys
from playwright.sync_api import sync_playwright
B='http://127.0.0.1:3100'; out=sys.argv[1]
with sync_playwright() as s:
    b=s.chromium.launch()
    for n,w,h in [('desktop',1280,800),('mobile',390,780)]:
        p=b.new_page(viewport={'width':w,'height':h},color_scheme='light'); p.goto(B+'/login'); p.screenshot(path=f'{out}/{n}-light-login.png')
        p.fill('[name=email]','manager@demo.test'); p.fill('[name=password]','demo-only-password'); p.click('button'); p.wait_for_url('**/inbox**')
        for page,sel,name in [('/','[data-alert]','home'),('/inbox?id=1','.bubble','chat'),('/appointments','article','appts'),('/reports','text=أداء المصادر','reports')]:
            p.goto(B+page); p.wait_for_selector(sel); p.screenshot(path=f'{out}/{n}-light-{name}.png')
    b.close()
