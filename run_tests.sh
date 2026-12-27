#!/bin/zsh
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
TEST_HOME="/tmp/bc_test_home"
mkdir -p "$TEST_HOME"

echo "=== [1/4] LuaJIT syntax & unit/integration tests ==="
luajit -e "assert(loadfile('$DIR/coach.lua'))"
HOME="$TEST_HOME" luajit "$DIR/tests/test_coach.lua"

echo "=== [2/4] Python verify analyzer syntax ==="
python3 -m py_compile "$DIR/analyze_verify.py"

echo "=== [3/4] Swift unit & mock HTTP streaming tests ==="
python3 - "$DIR" <<'PY'
import pathlib, subprocess, threading, http.server, json, os, sys, tempfile

base = pathlib.Path(sys.argv[1])
src = (base / 'BalatroCoach.swift').read_text(encoding='utf-8')
marker = '// Single-instance guard:'
idx = src.rfind(marker)
assert idx > 0, 'marker not found'
lib_src = src[:idx]
test_src = (base / 'tests' / 'test_swift.swift').read_text(encoding='utf-8')

with tempfile.TemporaryDirectory() as td:
    combined = pathlib.Path(td) / 'combined.swift'
    bin_path = pathlib.Path(td) / 'bc_swift_test'
    combined.write_text(lib_src + '\n' + test_src, encoding='utf-8')
    res = subprocess.run([
        'swiftc', '-O', str(combined),
        '-framework', 'AppKit', '-framework', 'Carbon', '-framework', 'CoreGraphics',
        '-o', str(bin_path)
    ], capture_output=True, text=True, timeout=60)
    if res.returncode != 0:
        print(res.stderr)
        raise SystemExit(1)

    class H(http.server.BaseHTTPRequestHandler):
        protocol_version = 'HTTP/1.1'
        def log_message(self, *a): pass
        def do_POST(self):
            n = int(self.headers.get('Content-Length', 0))
            if n > 0: _ = self.rfile.read(n)
            if self.path.startswith('/sse/'):
                chunks = [
                    ('data: ' + json.dumps({'choices':[{'delta':{'content':ch}}]}, ensure_ascii=False) + '\n\n').encode('utf-8')
                    for ch in ['推荐直接', '跳过商店。']
                ] + [b'data: [DONE]\n\n']
                body = b''.join(chunks)
                ctype = 'text/event-stream'
                code = 200
            elif self.path.startswith('/multiline/'):
                body = json.dumps({'choices':[{'message':{'content':'多行JSON回退成功'}}]}, ensure_ascii=False, indent=2).encode('utf-8')
                ctype = 'application/json'
                code = 200
            elif self.path.startswith('/reasoning_only/'):
                body = json.dumps({'choices':[{'message':{'content':'','reasoning_content':'深度分析中…'}}]}, ensure_ascii=False, indent=2).encode('utf-8')
                ctype = 'application/json'
                code = 200
            else:
                body = b'{"error":{"message":"mock boom"}}'
                ctype = 'application/json'
                code = 500
            self.send_response(code)
            self.send_header('Content-Type', ctype)
            self.send_header('Content-Length', str(len(body)))
            self.send_header('Connection', 'close')
            self.end_headers()
            self.wfile.write(body)

    srv = http.server.ThreadingHTTPServer(('127.0.0.1', 0), H)
    port = srv.server_address[1]
    t = threading.Thread(target=srv.serve_forever, daemon=True)
    t.start()
    env = dict(os.environ, MOCK_LLM_PORT=str(port))
    run = subprocess.run([str(bin_path)], env=env, capture_output=True, text=True, timeout=20)
    srv.shutdown()
    print(run.stdout, end='')
    if run.stderr:
        print(run.stderr, end='', file=sys.stderr)
    raise SystemExit(run.returncode)
PY

echo "=== [4/4] Sync check ==="
diff -q "$DIR/coach.lua" "$HOME/Library/Application Support/Balatro/Mods/BalatroCoach/coach.lua"
cmp -s "$DIR/balatro-coach" "$DIR/Balatro军师.app/Contents/Resources/balatro-coach"
echo "ALL_TESTS_AND_CHECKS_PASSED"
