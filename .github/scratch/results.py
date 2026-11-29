import json, subprocess, sys
p = sys.argv[1]; tag = sys.argv[2]
s = json.loads(subprocess.check_output(['xcrun','xcresulttool','get','test-results','summary','--path',p,'--format','json']))
print(f"SCRATCH_TOTAL {tag} total={s.get('totalTestCount')} passed={s.get('passedTests')} failed={s.get('failedTests')} skipped={s.get('skippedTests')} expectedFailures={s.get('expectedFailures')}")
t = json.loads(subprocess.check_output(['xcrun','xcresulttool','get','test-results','tests','--path',p,'--format','json']))
want = {w.split('/')[-1] for w in sys.argv[3:]}
def walk(n, parent=''):
    if n.get('nodeType') == 'Test Case':
        name = n.get('name','').replace('()','')
        if (want and name in want) or (not want and n.get('result') != 'Passed'):
            print(f"SCRATCH_CASE {tag} {parent}/{name} {n.get('result')}")
    for c in n.get('children', []) or []:
        walk(c, n.get('name','') if n.get('nodeType') == 'Test Suite' else parent)
for n in t.get('testNodes', []): walk(n)
