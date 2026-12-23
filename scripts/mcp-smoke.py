#!/usr/bin/env python3
"""Exercise the actual scoped MCP executable, never a provider or agent."""
import argparse
import json
import os
import select
from pathlib import Path
import subprocess
import tempfile
import time

if not __debug__: raise RuntimeError("Run MCP smoke without Python optimization")
parser=argparse.ArgumentParser()
parser.add_argument("helper")
parser.add_argument("app")
parser.add_argument("--version",required=True)
args=parser.parse_args()
helper=str(Path(args.helper).absolute())
app=str(Path(args.app).absolute())
def request(i,method,params=None):
    value={"jsonrpc":"2.0","id":i,"method":method}
    if params is not None:value["params"]=params
    return json.dumps(value)
def tool(i,name,arguments=None):
    return request(i,"tools/call",{"name":name,"arguments":arguments or {}})
lines=[
    request(1,"tools/list"),
    request(2,"initialize",{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"App Anatomy smoke","version":"1"}}),
    json.dumps({"jsonrpc":"2.0","method":"notifications/initialized"}),
    request(3,"tools/list"),tool(4,"get_inspection_summary"),tool(5,"get_components"),
    tool(6,"get_privacy_declarations"),tool(7,"get_nested_signatures"),
    tool(8,"get_components",{"path":"/Applications/NotApproved.app"}),
    tool(9,"read_file"),'{"jsonrpc":"2.0","id":1,"id":2,"method":"ping"}',
    request(10,"ping")
]
# Send one request and wait for its response before sending the next.
# A bulk communicate/EOF test alone would miss buffered pipe deadlocks.
frames=[]
transcript=bytearray()
with subprocess.Popen([helper,"--app",app],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE,bufsize=0) as process:
    try:
        for i,line in enumerate(lines):
            process.stdin.write((line+"\n").encode())
            if i==2:  # initialization notification has no response
                continue
            response=bytearray()
            deadline=time.monotonic()+30
            while not response.endswith(b"\n"):
                remaining=deadline-time.monotonic()
                if remaining<=0 or not select.select([process.stdout],[],[],remaining)[0]:
                    raise RuntimeError("Interactive MCP response timed out")
                chunk=os.read(process.stdout.fileno(),8192)
                if not chunk:raise RuntimeError("MCP process closed before response")
                response.extend(chunk)
                if len(response)>300_000 or response.count(10)>1:
                    raise RuntimeError("Oversized or extra MCP response")
            transcript.extend(response)
            frames.append(json.loads(response))
        process.stdin.close()
        if process.wait(timeout=10)!=0:
            raise RuntimeError("MCP process failed after EOF")
        if process.stdout.read(1):
            raise RuntimeError("Unexpected extra response")
    finally:
        if process.poll() is None:
            process.kill();process.wait(timeout=5)
assert len(frames)==11 and all(f["jsonrpc"]=="2.0" for f in frames)
order=[1,2,3,4,5,6,7,8,9,None,10]
assert [f["id"] for f in frames]==order
by={f["id"]:f for f in frames}
assert by[1]["error"]["code"]==-32000
assert by[2]["result"]["protocolVersion"]=="2025-11-25"
tools=by[3]["result"]["tools"]
assert [t["name"] for t in tools]==["get_inspection_summary","get_components","get_privacy_declarations",
    "get_bundled_launchd","get_root_capabilities","get_nested_signatures"]
assert all(t["annotations"]["readOnlyHint"] and not t["annotations"]["destructiveHint"] for t in tools)
def evidence(i):
    value=by[i]["result"]
    assert value["isError"] is False
    structured=value["structuredContent"]
    assert structured==json.loads(value["content"][0]["text"])
    assert structured["schema"]=="appanatomy.mcp.evidence/1"
    return structured["evidence"]
summary=evidence(4)
assert summary["version"]==args.version
assert summary["actualPermissions"]["state"]=="unavailable" and summary["observedNetworkEndpoints"]["state"]=="unavailable"
assert evidence(5)["state"]=="complete"
assert evidence(6)["state"] in ("complete","partial","unavailable")
nested=evidence(7)
assert nested["state"]=="complete"
assert "Contents/Helpers/AppAnatomyUpdater" in {r["path"] for r in nested["rows"]}
assert "Contents/PlugIns/AppAnatomyPreview.appex" in {r["path"] for r in nested["rows"]}
assert by[8]["error"]["code"]==-32602 and by[9]["error"]["code"]==-32602 and by[None]["error"]["code"]==-32700
assert by[10]["result"]=={}
assert app.encode() not in transcript and b"/Users/" not in transcript
# An invalid startup argument cannot open an arbitrary alternate subject.
refused=subprocess.run([helper,"--app",app,"--extra"],input=b"",capture_output=True,timeout=10)
assert refused.returncode!=0 and not refused.stdout
with tempfile.TemporaryDirectory(prefix="aa-mcp-alias-") as raw:
    alias=Path(raw)/"Alias.app"
    alias.symlink_to(app,target_is_directory=True)
    refused=subprocess.run([helper,"--app",str(alias)],input=b"",capture_output=True,timeout=10)
    assert refused.returncode!=0 and not refused.stdout
print(f"MCP stdio smoke: six read-only tools, version {summary['version']}, {nested['count']} separately verified nested candidates; path override refused.")
