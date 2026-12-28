import sys
from datetime import datetime, timedelta, timezone
from playwright.sync_api import sync_playwright
B='http://127.0.0.1:3100'; out=sys.argv[1]; d=(datetime.now(timezone.utc)+timedelta(hours=4,days=1)).strftime('%Y-%m-%d')
def login(p,e):
    p.goto(B+'/login'); p.fill('[name=email]',e); p.fill('[name=password]','demo-only-password'); p.click('button'); p.wait_for_url('**/inbox**')
with sync_playwright() as s:
    b=s.chromium.launch()
    for n,w,h in [('desktop',1280,800),('mobile',390,780)]:
        p=b.new_page(viewport={'width':w,'height':h},color_scheme='dark'); login(p,'reception@demo.test')
        p.goto(B+f'/appointments?svc=1&sd={d}'); p.wait_for_selector('a.chip'); p.screenshot(path=f'{out}/{n}-slots.png')
        q=b.new_page(viewport={'width':w,'height':h},color_scheme='dark'); login(q,'manager@demo.test')
        q.goto(B+'/data?t=services'); q.wait_for_selector('article'); q.screenshot(path=f'{out}/{n}-data.png')
        print(n,'side-scroll',q.evaluate('document.documentElement.scrollWidth')>w, p.evaluate('document.documentElement.scrollWidth')>w)
    b.close()
