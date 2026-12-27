import os
out = []
for e in os.ilistdir('/'):
    n = e[0]
    t = e[1]
    if t == 0x4000:
        out.append('D\t' + n)
    else:
        try:
            sz = os.stat(n)[6]
        except Exception:
            sz = -1
        out.append('F\t%d\t%s' % (sz, n))
f = open('listing.txt', 'w')
f.write('\n'.join(out))
f.close()
