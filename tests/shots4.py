import sys
from playwright.sync_api import sync_playwright
B='http://127.0.0.1:3100'; out=sys.argv[1]
with sync_playwright() as s:
    b=s.chromium.launch()
    for n,w,h in [('desktop',1280,800),('mobile',390,780)]:
        p=b.new_page(viewport={'width':w,'height':h},color_scheme='dark'); p.goto(B+'/login'); p.fill('[name=email]','manager@demo.test'); p.fill('[name=password]','demo-only-password'); p.click('button'); p.wait_for_url('**/inbox**')
        p.goto(B+'/reports'); p.wait_for_selector('text=أداء المصادر'); p.screenshot(path=f'{out}/{n}-reports.png'); a=p.evaluate('document.documentElement.scrollWidth')>w
        p.goto(B+'/settings'); p.wait_for_selector('[data-k=rules]'); p.locator('summary', has_text='د. عمر').click(); p.screenshot(path=f'{out}/{n}-settings.png'); print(n,'side-scroll',a,p.evaluate('document.documentElement.scrollWidth')>w)
    b.close()
