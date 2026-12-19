#!/bin/bash
UA='Mozilla/5.0 (Windows NT 10.0; Win64; x64)'
curl -s -A "$UA" 'https://www.catalog.update.microsoft.com/Search.aspx?q=VEN_10EC%26DEV_8168' -o s.html; echo "SEARCH bytes $(wc -c < s.html)"
grep -o '<tr id="[^"]*_R[0-9]*"' s.html | head -3
python3 - <<'PY'
import re
s=open('s.html',encoding='utf-8',errors='ignore').read()
rows=re.findall(r'<tr id="([0-9a-f-]+)_R(\d+)">(.*?)</tr>',s,re.S)
print("rows",len(rows))
for g,n,r in rows[:4]:
    cells=re.findall(r'<td[^>]*>(.*?)</td>',r,re.S)
    print(g,[re.sub(r'\s+',' ',re.sub('<[^>]+>','',c)).strip()[:80] for c in cells])
i=s.find('_R1"'); print(s[i-100:i+2500])
PY
G=$(grep -o '<tr id="[0-9a-f-]*_R1"' s.html | head -1 | sed 's/<tr id="//;s/_R1"//')
echo "GUID $G"
curl -s -A "$UA" -X POST 'https://www.catalog.update.microsoft.com/DownloadDialog.aspx' --data-urlencode "updateIDs=[{\"size\":0,\"languages\":\"\",\"uidInfo\":\"$G\",\"updateID\":\"$G\"}]" -o d.html; echo "DL bytes $(wc -c < d.html)"; grep -o "url = '[^']*'" d.html | head; grep -o "downloadInformation\[0\][^;]*;" d.html | head -20
curl -s -A "$UA" 'https://www.catalog.update.microsoft.com/Search.aspx?q=VID_046D%26PID_C52B' | grep -c '_R[0-9]*"'
curl -s -A "$UA" 'https://www.nvidia.com/Download/API/lookupValueSearch.aspx?TypeID=3' -o n.xml; echo "NV bytes $(wc -c < n.xml)"; head -c 600 n.xml; echo; grep -o '<LookupValue ParentID="[0-9]*"[^>]*><Name>GeForce RTX 3060</Name><Value>[0-9]*</Value>' n.xml | head -3
curl -s -A "$UA" 'https://gfwsl.geforce.com/services_toolkit/services/com/nvidia/services/AjaxDriverService.php?func=DriverManualLookup&psid=120&pfid=929&osID=57&languageCode=1033&isWHQL=1&dch=1&sort1=0&numberOfResults=1' | head -c 1500; echo
