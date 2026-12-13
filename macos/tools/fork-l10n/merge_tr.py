# merge_tr.py <keys.json> <translations.json> <Localization dir>
# translations.json: {"de": [169 strings in keys order], ...}; adds only the keys a file lacks, format kept
import sys, json, re
keys = json.load(open(sys.argv[1], encoding='utf-8'))
tr = json.load(open(sys.argv[2], encoding='utf-8'))
ph = re.compile(r'%@|%lld|\{n:03\}|\{n\}|\{a\}|\{A\}|\{name\}|\{ext\}|\{date\}')
for lang, arr in tr.items():
    assert len(arr) == len(keys), (lang, len(arr))
    for k, v in zip(keys, arr):
        assert sorted(ph.findall(k)) == sorted(ph.findall(v)), (lang, k, v)
    p = f"{sys.argv[3]}/{lang}.json"
    s = open(p, encoding='utf-8').read()
    existing = json.loads(s)
    lines = ''.join(f'{json.dumps(k, ensure_ascii=False)}: {json.dumps(v, ensure_ascii=False)},\n' for k, v in zip(keys, arr) if k not in existing)
    s = '{\n' + lines + s[2:]
    json.loads(s)
    open(p, 'w', encoding='utf-8').write(s)
    print(lang, 'added', lines.count('\n'))
