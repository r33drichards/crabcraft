# SPDX-License-Identifier: EPL-2.0
"""Adapt this ClojureWasm guest only for a single-threaded, unshared WasmCraft instance."""
from pathlib import Path
import re
from hashlib import sha256
import subprocess
import tempfile

root = Path(__file__).resolve().parent
guest = root / 'cljw.wasm'
if sha256(guest.read_bytes()).hexdigest() != '341598492e3498ab2f2f06c161e58670b3b2a44fa0f9d4c026b561469b768c2d':
    raise SystemExit("This adapter only supports the bundled v1.15.9 WASI build")
with tempfile.TemporaryDirectory() as folder:
    wat = Path(folder) / 'cljw.wat'
    subprocess.run(['wasm2wat', '--enable-all', guest, '-o', wat], check=True)
    source = wat.read_text()


assert ' shared)' not in source
helpers = {}
def lower(match):
    instr, offset = match.groups()
    if instr in ('load','load8_u','store','store8'):
        return '    i32.'+instr+offset
    byte = instr.startswith("rmw8.")
    assert byte or instr.startswith('rmw.')
    op = instr.split('.')[1].removesuffix('_u')
    key = (instr,offset)
    if key in helpers:
        return '    call '+helpers[key][0]
    name = '$single'+str(len(helpers))
    load,store=('i32.load8_u','i32.store8') if byte else ('i32.load','i32.store')
    if op == 'cmpxchg':
        extra = ' (param $replace i32)'
        expected = '(i32.and (local.get $v) (i32.const 255))' if byte else '(local.get $v)'
        update = f'(if (i32.eq (local.get $old) {expected}) (then ({store}{offset} (local.get $p) (local.get $replace))))'
    else:
        assert op in ('xchg','add','sub','or','xor')
        extra = ''
        new = '(local.get $v)' if op == 'xchg' else f'(i32.{op} (local.get $old) (local.get $v))'
        update = f'({store}{offset} (local.get $p) {new})'
    helpers[key] = (name,f"""  (func {name} (param $p i32) (param $v i32){extra} (result i32)
    (local $old i32)
    (local.set $old ({load}{offset} (local.get $p)))
    {update}
    (local.get $old))
""")
    return '    call '+name
source,n=re.subn(r'^ +i32\.atomic\.([a-z_0-9.]+)((?: offset=[0-9]+)?)$',lower,source,flags=re.M)
print(n,'instructions,',len(helpers),'helpers')
assert n == 188
# On pipes, positional writes should report ESPIPE so Zig retries with
# ordinary fd_write. Leave positioned writes on other fds untouched.
assert '"fd_pwrite" (func (;9;) (type 28))' in source
source, count = re.subn(r'^ +call 9$', '    call $stream_pwrite', source, flags=re.M)
assert count == 2
stream = '''  (func $stream_pwrite (param i32 i32 i32 i64 i32) (result i32)
    (if (i32.or (i32.eq (local.get 0) (i32.const 1)) (i32.eq (local.get 0) (i32.const 2)))
      (then (return (i32.const 70))))
    (call 9 (local.get 0) (local.get 1) (local.get 2) (local.get 3) (local.get 4)))
'''
# Active data loading in CraftOS-PC 2.8.3 gets slow for very large strings.
# Split into adjacent small segments without changing any linear addresses.
def split_data(match):
    address = int(match.group(1))
    tokens = re.findall(r'\\(?:[0-9a-f]{2}|["\\])|[^\\]', match.group(2))
    assert ''.join(tokens) == match.group(2)
    return '\n'.join('  (data (i32.const %d) "%s")' %
                     (address + i, ''.join(tokens[i:i+1024]))
                     for i in range(0, len(tokens), 1024))

assert "memory.init" not in source and "data.drop" not in source
source, count = re.subn(r'^  \(data \(;\d+;\) \(i32.const (\d+)\) "(.*)"\)', split_data, source, flags=re.M)
assert count == 2
where=source.index('  (table (;0;)')
with tempfile.TemporaryDirectory() as folder:
    wat = Path(folder) / 'single.wat'
    wat.write_text(source[:where]+stream+''.join(pair[1] for pair in helpers.values())+source[where:])
    subprocess.run(['wat2wasm', wat, '-o', root / 'cljw-cc.wasm'], check=True)
