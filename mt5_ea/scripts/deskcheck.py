#!/usr/bin/env python3
"""Static desk-check for MQL5 sources, because nothing here compiles them.

This repo has no MQL5 compiler and no MQL5 test harness, so every .mq5/.mqh
change ships on review alone. This catches the two mistakes that are both
easy to make and invisible until MetaEditor refuses the file:

  1. Unbalanced braces/parens (comments, strings and char literals stripped
     first, so a brace inside a string doesn't produce a phantom error).
  2. StringFormat/PrintFormat argument arity -- a format string whose
     specifier count disagrees with the number of arguments passed. MQL5
     does not check this, and the result is garbage in the Experts log or a
     crash, usually only on the rare branch that logs.

Usage:
    python3 mt5_ea/scripts/deskcheck.py mt5_ea/*.mqh mt5_ea/*.mq5

Exit status is 0 when clean, 1 otherwise, so it can gate CI.

KNOWN LIMITATION, stated because a false "FAILED" is worse than no tool:
the arity check cannot parse format strings assembled by concatenation or
carrying heavily escaped JSON (the big SendBasketStatus/SendRescueStatus
builders), and it counts each `? :` ternary argument twice because it
splits arguments on top-level commas. Those report a spurious mismatch.
Verify such a hit by hand before believing it.

Three fire as of the Phase 8-15 review, and all three were counted by hand
and are correct:

  RescueHedge.mqh   RescueConfigJson        19 specifiers / 19 args
  BridgeEA.mq5      SendBasketStatus leg    16 specifiers / 16 args
  BridgeEA.mq5      BuildAccountInfoJson    11 specifiers / 11 args

Re-check this list when it drifts rather than trusting it: an earlier
version of this note named the structure builder instead of the account-info
one, which would have let a genuine new mismatch hide behind "known".

An earlier version of this script also counted `%%` followed by a space and
a conversion letter (`"%.1f%% give-back"`) as a second specifier, because
its flag character class included a space, making `% g` match. That fix is
why this file is checked in rather than rewritten from memory each time.
"""

import re, sys

def strip(src):
    out=[];i=0;n=len(src)
    while i<n:
        c=src[i]
        if c=='/' and i+1<n and src[i+1]=='/':
            while i<n and src[i]!='\n': i+=1
        elif c=='/' and i+1<n and src[i+1]=='*':
            i+=2
            while i+1<n and not (src[i]=='*' and src[i+1]=='/'): i+=1
            i+=2
        elif c=='"':
            i+=1
            while i<n:
                if src[i]=='\\': i+=2; continue
                if src[i]=='"': i+=1; break
                i+=1
        elif c=="'":
            i+=1
            while i<n:
                if src[i]=='\\': i+=2; continue
                if src[i]=="'": i+=1; break
                i+=1
        else:
            out.append(c); i+=1
    return ''.join(out)

def split_args(s):
    d=0;cur='';parts=[];i=0
    while i<len(s):
        c=s[i]
        if c=='"':
            cur+=c;i+=1
            while i<len(s):
                cur+=s[i]
                if s[i]=='\\': cur+=s[i+1];i+=2;continue
                if s[i]=='"': i+=1;break
                i+=1
            continue
        if c in '([': d+=1
        if c in ')]': d-=1
        if c==',' and d==0: parts.append(cur);cur='';i+=1;continue
        cur+=c;i+=1
    if cur.strip(): parts.append(cur)
    return parts

ok=True
for path in sys.argv[1:]:
    src=open(path,encoding='utf-8',errors='replace').read()
    s=strip(src)
    for open_c,close_c,name in [('{','}','brace'),('(',')','paren')]:
        if s.count(open_c)!=s.count(close_c):
            ok=False
            print(f"{path}: {name} MISMATCH {s.count(open_c)} vs {s.count(close_c)}")
    # format-arity
    for m in re.finditer(r'\b(StringFormat|PrintFormat)\s*\(', src):
        start=m.end();d=1;i=start
        while i<len(src) and d>0:
            if src[i]=='"':
                i+=1
                while i<len(src):
                    if src[i]=='\\': i+=2;continue
                    if src[i]=='"': i+=1;break
                    i+=1
                continue
            if src[i]=='(': d+=1
            elif src[i]==')': d-=1
            i+=1
        body=src[start:i-1]
        args=split_args(body)
        if not args: continue
        fmt=args[0].strip()
        if not fmt.startswith('"'): continue
        lit=''.join(re.findall(r'"((?:[^"\\]|\\.)*)"',fmt))
        lit=lit.replace('%%','')
        specs=len(re.findall(r'%[-+#0-9.]*(?:I64[duxX]|ll[duxX]|[dioxXucsfeEgGp])', lit))
        got=len(args)-1
        if specs!=got:
            ok=False
            line=src[:m.start()].count('\n')+1
            print(f"{path}:{line}: {m.group(1)} expects {specs} args, got {got}")
print("DESK-CHECK CLEAN" if ok else "DESK-CHECK FAILED")
sys.exit(0 if ok else 1)
