import re,sys,urllib.request,concurrent.futures as cf
def f(u):
    base,_,a=u.partition('#')
    r=None
    for _ in range(3):
        try:
            r=urllib.request.urlopen(urllib.request.Request(base,headers={'User-Agent':'Mozilla/5.0 (X11; Linux x86_64) docs-link-check'}),timeout=25); h=r.read().decode('utf8','replace'); break
        except Exception as e: err=e
    if r is None: return f'FAIL {u} {err}'
    if not a: return f'ok   {u} -> {r.geturl()}'
    ids=set(re.findall(r'(?:id|name)=["\']?([^"\'\s>]+)',h))
    if a in ids: return f'ok   {u}'
    near=[i for i in ids if a.lower()[:10] in i.lower()][:5]
    return f'ANCHOR {u} not in the served HTML; similar: {near}'
with cf.ThreadPoolExecutor(8) as p:
    for l in p.map(f,open('.github/tmp/links.txt').read().split()): print(l)
