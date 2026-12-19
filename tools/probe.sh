#!/bin/bash
UA='Mozilla/5.0 (Windows NT 10.0; Win64; x64)'
for u in https://learn.microsoft.com/en-us/windows/release-health/windows11-release-information https://learn.microsoft.com/en-us/windows/release-health/release-information; do
curl -sL -A "$UA" "$u" -o r.html; echo "== $u bytes $(wc -c < r.html)"
python3 - <<'PY'
import re
s=open('r.html',encoding='utf-8',errors='ignore').read()
i=s.find('<table'); print(re.sub(r'\s+',' ',s[i:i+3000]))
print('BUILDS', re.findall(r'\b2\d{4}\.\d{3,5}\b', s)[:20])
PY
done
curl -sIL -A "$UA" 'https://go.microsoft.com/fwlink/?linkid=2171764' | grep -i '^location\|^HTTP\|content-length' | head
