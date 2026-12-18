#!/usr/bin/env python3
"""Extract the pure-computation JS assets from an upstream HongGuoTV web package.

Upstream (ILikeVideo/HongGuoTV) ships binary packages only. The Samsung Tizen
WGT is a zip containing the whole web client; its bundled `app.js` contains a
self-contained CommonJS module with the request-signing primitives, and
`algorithm-worker.js` + `algorithm.json` are the OTA playback algorithm.

This script cuts out ONLY those pure-computation modules (no DOM / React / fetch
dependencies) and appends small JSON-in/JSON-out helpers so a tvOS app can drive
them from JavaScriptCore. It never copies the upstream UI or React bundle.

Usage:
    python3 scripts/extract_upstream_assets.py /path/to/tizen.wgt
    python3 scripts/extract_upstream_assets.py --dir /path/to/unzipped/wgt
"""
from __future__ import annotations

import argparse
import glob
import json
import shutil
import sys
import tempfile
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RES = ROOT / "HongGuoAppleTV" / "Resources"

# --- helpers appended to the extracted signing library -----------------------
SIGN_HELPERS = r"""
;globalThis.HGSign = (function(){
  var M = ML();
  var dev = M.DEVICE, UA = M.APP_UA;
  var B = O.Buffer;
  function enc(n){return encodeURIComponent(String(n==null?"":n)).replace(/[!'()]/g,function(i){return "%"+i.charCodeAt(0).toString(16).toUpperCase()})}
  function nS(n){return Object.entries(n).map(function(p){return enc(p[0])+"="+enc(p[1])}).join("&")}
  function sign(url, params, body, now){
    params=params||{}; now=now||Date.now();
    var a=Math.floor(now/1e3), r=body==null?null:B.from(body), s=now, q,full;
    for(var u=0;u<128;u++){
      s=now+u; q=nS(Object.assign({},params,{ts:String(a),_rticket:String(s)}));
      full=url+"?"+q;
      if(M.branchOf(full,r,a)===0) break;
    }
    var h={Accept:"application/json; charset=utf-8,application/x-protobuf","x-ss-req-ticket":String(s),"x-tt-request-tag":"t=0;n=0","sdk-version":"2","passport-sdk-version":"50561","x-xs-from-web":"0","x-khronos":String(a),"x-ladon":M.be32(a).toString("base64"),"x-argus":M.le32(a).toString("base64"),"x-gorgon":M.xGorgon(q,r,a,Math.floor(Math.random()*65536)),"x-helios":M.helios(a),"x-medusa":M.buildMedusa(full,r,a),"x-tt-dt":""};
    if(body!=null)Object.assign(h,{"Content-Type":"application/json; charset=UTF-8","x-vc-bdturing-sdk-version":"3.7.2.cn","x-ss-stub":M.md5(r).toUpperCase()});
    return {url:full,headers:h,body:body==null?null:body};
  }
  function device(){
    var x=Object.assign({},dev); delete x.iid; delete x.device_id;
    return Object.assign(x,{version_code:"73932",version_name:"7.3.9.32",manifest_version_code:"73932",update_version_code:"73932",pv_player:"73932"});
  }
  function decryptSpadeUrl(url, seedB64){
    if(!seedB64) return url||"";
    try { return M.decryptSpadeUrl(url, B.from(seedB64,"base64")); } catch(e){ return url||""; }
  }
  function deriveContentKey(spadeA){
    try { return Array.from(M.deriveContentKey(spadeA)); } catch(e){ return []; }
  }
  return {
    APP_UA: UA, VIDEO_UA: M.VIDEO_UA,
    device: device, sign: sign,
    decryptSpadeUrl: decryptSpadeUrl, deriveContentKey: deriveContentKey,
    // JSON-in / JSON-out entry points for JavaScriptCore bridges.
    deviceJSON: function(){ return JSON.stringify(device()); },
    signJSON: function(s){
      var m=JSON.parse(s);
      return JSON.stringify(sign(m.url, m.params||{}, m.body||null, m.now||Date.now()));
    },
    cryptoJSON: function(s){
      var m=JSON.parse(s), out={};
      if(m.url) out.url=decryptSpadeUrl(m.url,m.seed||"");
      if(m.spadeA) out.key=deriveContentKey(m.spadeA);
      return JSON.stringify(out);
    }
  };
})();
})();
"""

# --- helpers appended to the algorithm worker --------------------------------
ALGO_HELPERS = r"""
;globalThis.HGAlgoCall = function(s){
  var m = JSON.parse(s);
  globalThis.__hgResult = null;
  self.onmessage({data:{id:m.id||1, method:m.method, input:m.input, bundle:m.bundle}});
  return JSON.stringify(globalThis.__hgResult);
};
"""


def find(d: Path, pattern: str) -> Path:
    hits = sorted(d.glob(pattern))
    if not hits:
        raise SystemExit(f"missing asset: {pattern} under {d}")
    return hits[0]


def build_sign_lib(app_js: Path) -> str:
    s = app_js.read_text(encoding="utf-8", errors="ignore")
    marker = "DL.exports="
    at = s.find(marker)
    if at < 0:
        raise SystemExit("upstream app.js layout changed: DL.exports not found")
    end = s.find("});", at)
    if end < 0:
        raise SystemExit("upstream app.js layout changed: module end not found")
    end += 3
    # The bundle is wrapped in (()=>{ ... })(); close that wrapper after helpers.
    return s[:end] + SIGN_HELPERS


def build_algo_worker(worker: Path) -> str:
    s = worker.read_text(encoding="utf-8", errors="ignore")
    if "globalThis.HGAlgoCall" in s:
        s = s.split(";globalThis.HGAlgoCall")[0]
    return s + ALGO_HELPERS


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("package", nargs="?", help="path to upstream .wgt (tizen) package")
    ap.add_argument("--dir", help="already-unpacked web client directory")
    args = ap.parse_args()

    tmp = None
    if args.dir:
        d = Path(args.dir)
    elif args.package:
        tmp = tempfile.mkdtemp(prefix="hg-upstream-")
        with zipfile.ZipFile(args.package) as z:
            z.extractall(tmp)
        d = Path(tmp)
    else:
        ap.error("provide a .wgt package or --dir")

    try:
        app_js = find(d, "ui-*/app.js")
        worker = find(d, "ui-*/algorithm-worker.js")
        algo = find(d, "ui-*/algorithm.json")
        sign_lib = build_sign_lib(app_js)
        algo_worker = build_algo_worker(worker)
        algo_text = algo.read_text(encoding="utf-8")

        # sanity: algorithm bundle must carry the expected contract
        cfg = json.loads(algo_text)
        if not cfg.get("script") or not cfg.get("tests"):
            raise SystemExit("algorithm bundle incomplete")

        RES.mkdir(parents=True, exist_ok=True)
        (RES / "sign-lib.js").write_text(sign_lib, encoding="utf-8")
        (RES / "algorithm-worker.js").write_text(algo_worker, encoding="utf-8")
        # NOTE: do NOT overwrite Resources/algorithm.json here. The WGT carries
        # an older built-in algorithm; the current one ships in the release APK
        # and is maintained by scripts/sync_upstream.py.

        meta = {
            "signLibBytes": len(sign_lib.encode()),
            "algorithmWorkerBytes": len(algo_worker.encode()),
            "algorithmVersion": cfg.get("version", ""),
            "source": str(Path(args.package or args.dir).name),
        }
        (RES / "assets.json").write_text(json.dumps(meta, ensure_ascii=False, indent=2) + "\n")
        print(json.dumps(meta, ensure_ascii=False))
        return 0
    finally:
        if tmp:
            shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    raise SystemExit(main())
