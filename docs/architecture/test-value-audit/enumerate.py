import os,re,random,sys,json
root='Tests'
decls=[];excluded=[]
for dp,_,fs in os.walk(root):
    for f in fs:
        if not f.endswith('.swift'): continue
        p=os.path.join(dp,f); src=open(p,encoding='utf-8').read()
        disabled='#if PORT_TESTS_TO_NEW_RULEBOOK_API' in src
        # blank out comments and string literals, keeping line structure
        def blank(m): return re.sub(r'[^\n]',' ',m.group(0))
        code=re.sub(r'#"""[\s\S]*?"""#|"""[\s\S]*?"""|#"[^\n]*?"#|"(?:\\.|[^"\\\n])*"|//[^\n]*|/\*[\s\S]*?\*/',blank,src)
        xct='XCTestCase' in code
        seen={}
        for m in re.finditer(r'@Test\b',code):
            fm=re.compile(r'\bfunc\s+(`?[^\s(<`]+`?)').search(code,m.end())
            seen[fm.start()]=fm.group(1)
        if xct:
            for fm in re.finditer(r'\bfunc\s+(test\w*)\s*\(\s*\)',code):
                head=code[max(0,fm.start()-80):fm.start()].split('\n')[-1]
                if 'private' not in head and 'static' not in head: seen.setdefault(fm.start(),fm.group(1))
        for pos,name in sorted(seen.items()):
            rec=(p,code.count('\n',0,pos)+1,name)
            (excluded if disabled else decls).append(rec)
decls.sort();excluded.sort()
order=list(range(len(decls)));random.Random(278).shuffle(order)
S=sys.argv[1]
with open(S+'/shuffled.tsv','w') as o:
    for n,i in enumerate(order,1): o.write(f'{n}\t{os.path.relpath(decls[i][0], "Tests/SpinLabAppTests")}\t{decls[i][1]}\t{decls[i][2]}\n')
print('included',len(decls),'excluded',len(excluded),'files',len({d[0] for d in decls}))
