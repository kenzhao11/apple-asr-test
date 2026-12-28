import csv
import sys

with open(sys.argv[1], encoding="utf-8", newline="") as stream:
    reader = csv.DictReader(stream)
    assert reader.fieldnames == ["file", "method", "text", "seconds", "mem_mb", "error"]
    rows = list(reader)
assert len(rows) == 6, rows
assert len({(row['file'], row['method']) for row in rows}) == 6
assert {(row['file'], row['method']) for row in rows} == {
    ('__load__', 'NG'), ('__load__', 'NC'),
    ('1m/en_01.wav', 'NG'), ('1m/en_01.wav', 'NC'),
    ('2m/zh_01.wav', 'NG'), ('2m/zh_01.wav', 'NC'),
}
for row in rows:
    assert row['method'] in ('NG', 'NC')
    assert float(row['mem_mb']) > 0
    if row['method'] == 'NG' and row['file'] != '__load__' and row['error']:
        assert 'Metal' in row['error'] or 'GPU' in row['error'] or 'GGML' in row['error'], row
    if row['method'] == 'NC' or row['file'] == '__load__' and row['method'] == 'NC':
        assert not row['error'], row
        assert float(row['seconds']) >= 0
        if row['file'] != '__load__':
            assert float(row['seconds']) > 0
            assert row['text'].strip(), row
print('NC two-file smoke and NG result/error recording passed')
