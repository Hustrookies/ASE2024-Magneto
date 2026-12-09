#!/usr/bin/env python3
"""链签名：把 puring-method-call-chain.json 里的链压成「方法签名序列的哈希」。

用法：
  chain_signature.py [--json] <路径>...
    路径可以是 puring-method-call-chain.json 本身、rep 目录、或 rep 下的 output 目录。

文本输出（每行一个输入）：
  <解析到的文件>\tchains=<链数>\tset_sig=<集合签名>

为什么需要它：B1 要用「链稳定性」把 84 个（客户端, 漏洞）对分成 stable / unstable，
只有 stable 的对才能进广度筛与深度消融——否则两臂跑的根本不是同一条链，
11 月的 QLExpress 就是这样得出「full 臂 LLM 请求数反而更高」的假象。

判据是**集合签名**而不是链的条数、也不是 chain_index（SPEC2 §3.1）：
  - 条数相同不代表是同一条链（换一条链进来、条数不变）；
  - chain_index 相同更不代表（validator 有 6 条 puring 链但只 fuzz 前 2 条，
    两臂的第 0 条未必对应同一条链）；
  - 顺序不能算进判据：上游调用图构建启用 set_num_threads(15) 并发，
    基线快照就记录过 method-call-chain.json「顺序不同、链集合相同」属既有行为。
所以 set_sig 取「各链签名排序后再哈希」，是一个多重集合签名。

签名口径：一条链的签名 = 其 chain 数组（Soot 方法签名字符串序列）逐元素以 \n 连接后的
sha256 前 16 位。只取方法序列、不含 vuls 与 stepScores——后两者随运行波动，
把它们算进去会让「同一条链」被判成不同链。
"""
import argparse
import hashlib
import json
import sys
from pathlib import Path

PURING_NAME = "puring-method-call-chain.json"

SIG_LEN = 16


class UnusableInput(Exception):
    """输入路径找不到 puring 产物，或产物不是预期的结构。

    硬失败而非跳过：链稳定性是 B1 的筛选判据，静默把某个 rep 当成「无链」
    会让一个本该 unstable 的对被判成 stable，进而混进深度消融。
    """


def resolve(path):
    """把用户给的路径解析到具体的 puring-method-call-chain.json。"""
    p = Path(path)
    if p.is_file():
        return p
    for candidate in (p / PURING_NAME, p / "output" / PURING_NAME):
        if candidate.is_file():
            return candidate
    raise UnusableInput(
        f"{path}: 找不到 {PURING_NAME}（既不是该文件本身，其下与 output/ 下也没有）")


def hash_methods(methods):
    """方法签名序列 -> sha256 前 16 位。**全仓唯一的签名口径**。

    聚合器写 chains.csv 的 chain_sig 列也走这里（B3 的 CMH 分层变量）。
    两处各写一遍 sha256 迟早漂移，而漂移的后果是「同一条链被判成两条」：
    分层表被切碎、每层的 n 变小、CMH 功效凭空消失，而且不会报错。
    """
    digest = hashlib.sha256("\n".join(str(m) for m in methods).encode("utf-8"))
    return digest.hexdigest()[:SIG_LEN]


def chain_sig(entry, source):
    """单条链的签名：方法签名序列的 sha256 前 16 位。"""
    methods = entry.get("chain") if isinstance(entry, dict) else None
    if not isinstance(methods, list):
        raise UnusableInput(
            f"{source}: 某条链缺少 chain 数组或它不是列表，实际为 {type(methods).__name__}")
    return hash_methods(methods)


def summarize(path):
    """返回该输入的 {path, n_chains, set_sig, chain_sigs}。"""
    source = resolve(path)
    try:
        data = json.loads(source.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        raise UnusableInput(f"{source}: 无法解析为 JSON——{type(exc).__name__}: {exc}")
    if not isinstance(data, list):
        raise UnusableInput(
            f"{source}: 顶层应为链的列表，实际是 {type(data).__name__}")
    sigs = [chain_sig(entry, source) for entry in data]
    set_sig = hashlib.sha256("\n".join(sorted(sigs)).encode("utf-8")).hexdigest()[:SIG_LEN]
    return {"path": str(source), "n_chains": len(sigs),
            "set_sig": set_sig, "chain_sigs": sigs}


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("paths", nargs="+",
                    help="puring-method-call-chain.json、rep 目录、或 rep 下的 output 目录")
    ap.add_argument("--json", action="store_true", dest="as_json",
                    help="输出机器可读的 JSON（dataset/chain_signatures.json 用它）")
    args = ap.parse_args()

    results = {}
    try:
        for path in args.paths:
            results[path] = summarize(path)
    except UnusableInput as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1

    if args.as_json:
        payload = {k: {"resolved": v["path"], "n_chains": v["n_chains"],
                       "set_sig": v["set_sig"], "chain_sigs": v["chain_sigs"]}
                   for k, v in results.items()}
        print(json.dumps(payload, indent=2, ensure_ascii=False))
    else:
        for key, value in results.items():
            print(f"{key}\tchains={value['n_chains']}\tset_sig={value['set_sig']}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
