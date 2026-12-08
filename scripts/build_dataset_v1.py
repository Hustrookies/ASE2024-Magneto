#!/usr/bin/env python3
"""构建统一数据集 V1：把三方 baseline 都覆盖到的 (客户端, 漏洞) 对整理成一张 19 列的表。

用法：
  build_dataset_v1.py [--repo-root <路径>] [--out-dir <路径>]
    --repo-root  默认取本脚本所在仓库的根（含 Evaluation_Data/ 与 Magneto/）
    --out-dir    默认 <repo-root>/dataset

产出：
  <out-dir>/dataset_v1.csv    表头 + N 行 × 19 列，按 pair_id 排序

三方布局方向**相反**，必须按各自方向归一化：
  ours-evaluate/<客户端>/<漏洞>/result.json
  vesta-evaluate/<漏洞>/<客户端>/result.json
  mimicry-evaluate/<漏洞>/<客户端>/result.json
且客户端路径可以是多级的（ninja/ninja-core、CarStoreApi/account/account-web），
所以归一化按「首段是漏洞」还是「末段是漏洞」切分，而不是按固定深度取。

只保留三方交集：本系统、Vesta、Mimicry 三方的结果都录在仓库里的那批对，
才能做四方对比。交集大小会打印出来自证（当前应为 84）。

build_status 与 chain_stability 初值为 pending，由 batch_runner 批跑 84×3 次
--skip-fuzz 之后用 backfill_dataset.py 回填；validate_dataset.py 会拒绝 pending。
"""
import argparse
import csv
import json
import sys
from pathlib import Path

COLUMNS = [
    "pair_id", "client_repo", "client_module", "vuln_id", "upstream_ga",
    "affected_versions", "vul_method_signature", "testcase_class", "testcase_method",
    "expected_throwable", "validate_return_value", "ours_result", "vesta_result",
    "mimicry_result", "client_source_path", "groundtruth_path", "build_status",
    "chain_stability", "notes",
]

# 三方各自的目录名与布局方向
SOURCES = [
    ("ours", "ours-evaluate", False),
    ("vesta", "vesta-evaluate", True),
    ("mimicry", "mimicry-evaluate", True),
]

RESULT_NAME = "result.json"

PENDING = "pending"


class DatasetError(Exception):
    """数据集无法构建（缺 metainfo、结构不符预期等）。

    硬失败而不是留空列：upstream_ga 等字段是 B2 多样性配额（≥3 个不同 upstream_ga）
    的输入，静默留空会让配额检查在残缺数据上"通过"。
    """


def collect(ed_root, subdir, vuln_first):
    """归一化一方的布局，返回 {(client_module, vuln_id): 仓库相对路径}。"""
    base = ed_root / subdir
    if not base.is_dir():
        raise DatasetError(f"{base}: 目录不存在，无法归一化 {subdir}")
    found = {}
    for path in base.rglob(RESULT_NAME):
        parts = path.relative_to(base).parent.parts
        if not parts:
            continue
        if vuln_first:
            vuln, client = parts[0], "/".join(parts[1:])
        else:
            vuln, client = parts[-1], "/".join(parts[:-1])
        if not client:
            # 客户端为空说明布局与预期不符；静默丢掉会让交集数悄悄变小
            raise DatasetError(f"{path}: 归一化后客户端路径为空（{subdir} 的布局与预期不符）")
        found[(client, vuln)] = path
    return found


def versions_text(metainfo):
    """complete_version 可能是列表也可能是单个字符串；一律拼成分号分隔的文本。"""
    raw = metainfo.get("complete_version")
    if raw is None:
        return ""
    if isinstance(raw, list):
        return ";".join(str(v) for v in raw)
    return str(raw)


def pick_testcase(testcases):
    """从多个 testcase 里确定性地取一个。

    9/32 个漏洞有多个 testcase，其中 7 个的各 testcase 连 vulMethodSignature 都不同。
    而工具运行时是用 RandomUtil.randomChoose 随机挑的（RESULTS §6.3），
    所以这里必须：① 取值规则与文件内顺序无关，② 把「共几个、取了哪个」写进 notes 披露。
    按 (className, methodName) 排序取第一个——不依赖 metainfo.json 里的书写顺序，
    否则上游重排一次字段，数据集就会静默变样、重跑 diff 不再为空。
    """
    ordered = sorted(testcases,
                     key=lambda t: (str(t.get("className") or ""), str(t.get("methodName") or "")))
    return ordered[0], len(testcases)


def build(repo_root):
    ed_root = repo_root / "Evaluation_Data"
    gt_root = repo_root / "Magneto" / "groundtruth"
    client_apps = ed_root / "client-apps"

    per_source = {}
    for name, subdir, vuln_first in SOURCES:
        per_source[name] = collect(ed_root, subdir, vuln_first)

    keys = None
    for name, _, _ in SOURCES:
        current = set(per_source[name])
        keys = current if keys is None else (keys & current)
    keys = sorted(keys)

    counts = " ".join(f"{name}={len(per_source[name])}" for name, _, _ in SOURCES)
    print(f"三方 {RESULT_NAME} 计数: {counts}")
    clients = {c for c, _ in keys}
    vulns = {v for _, v in keys}
    print(f"三方交集 = {len(keys)}（客户端 {len(clients)} 个 × 漏洞 {len(vulns)} 个）")
    if not keys:
        raise DatasetError("三方交集为空——布局归一化的方向多半写反了")

    rows, warnings = [], []
    for client, vuln in keys:
        meta_path = gt_root / vuln / "metainfo.json"
        if not meta_path.is_file():
            raise DatasetError(f"{meta_path}: 缺 metainfo.json，无法补 upstream_ga 等字段")
        try:
            metainfo = json.loads(meta_path.read_text(encoding="utf-8"))
        except (OSError, ValueError) as exc:
            raise DatasetError(f"{meta_path}: 无法解析——{type(exc).__name__}: {exc}")

        testcases = metainfo.get("testcases") or []
        if not testcases:
            raise DatasetError(f"{meta_path}: testcases 为空，无法确定漏洞方法签名")
        testcase, n_testcases = pick_testcase(testcases)

        throwable = testcase.get("exceptedThrowable")
        need_return = testcase.get("needValidateReturnValue")
        notes = []
        if n_testcases > 1:
            notes.append(f"testcase_count={n_testcases}")
            notes.append("testcase_rule=sorted-by-(className,methodName)[0]")
            notes.append("tool-picks-randomly(RandomUtil.randomChoose)")

        source_rel = client_apps.relative_to(repo_root).as_posix() + "/" + client
        if not (client_apps / client).is_dir():
            warnings.append(f"{client}: 客户端源码缺失（{source_rel} 不存在）")
            notes.append("client_source_missing")

        rows.append({
            # pair_id 里的 / 换成 +：它要直接当 batch_runner 的 rep_id 用，
            # 而 rep_id 含 / 会在 workdir 下建出嵌套目录、让「rep 目录数」这类统计失真。
            "pair_id": f"{client.replace('/', '+')}__{vuln}",
            "client_repo": client.split("/")[0],
            "client_module": client,
            "vuln_id": vuln,
            "upstream_ga": f"{metainfo.get('groupId', '')}:{metainfo.get('artifactId', '')}",
            "affected_versions": versions_text(metainfo),
            "vul_method_signature": testcase.get("vulMethodSignature") or "",
            "testcase_class": testcase.get("className") or "",
            "testcase_method": testcase.get("methodName") or "",
            "expected_throwable": "None" if throwable is None else str(throwable),
            "validate_return_value": "" if need_return is None else str(bool(need_return)).lower(),
            "ours_result": per_source["ours"][(client, vuln)].relative_to(repo_root).as_posix(),
            "vesta_result": per_source["vesta"][(client, vuln)].relative_to(repo_root).as_posix(),
            "mimicry_result": per_source["mimicry"][(client, vuln)].relative_to(repo_root).as_posix(),
            "client_source_path": source_rel,
            "groundtruth_path": gt_root.relative_to(repo_root).as_posix() + "/" + vuln,
            "build_status": PENDING,
            "chain_stability": PENDING,
            "notes": "; ".join(notes),
        })

    rows.sort(key=lambda r: r["pair_id"])
    for text in warnings:
        print(f"WARNING: {text}", file=sys.stderr)
    return rows


def main():
    default_root = Path(__file__).resolve().parent.parent
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--repo-root", default=str(default_root),
                    help="含 Evaluation_Data/ 与 Magneto/ 的仓库根（默认：本脚本所在仓库）")
    ap.add_argument("--out-dir", default=None, help="输出目录（默认 <repo-root>/dataset）")
    args = ap.parse_args()

    repo_root = Path(args.repo_root).resolve()
    out_dir = Path(args.out_dir) if args.out_dir else repo_root / "dataset"

    try:
        rows = build(repo_root)
    except DatasetError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1

    out_dir.mkdir(parents=True, exist_ok=True)
    target = out_dir / "dataset_v1.csv"
    with target.open("w", newline="", encoding="utf-8") as fh:
        writer = csv.DictWriter(fh, fieldnames=COLUMNS, extrasaction="ignore")
        writer.writeheader()
        writer.writerows(rows)

    multi_rows = [r for r in rows if "testcase_count=" in r["notes"]]
    multi_vulns = {r["vuln_id"] for r in multi_rows}
    print(f"写出 {target}：{len(rows)} 行 × {len(COLUMNS)} 列")
    print(f"  其中 {len(multi_vulns)} 个漏洞（对应 {len(multi_rows)} 行）有多个 testcase，"
          f"取值规则已写进 notes")
    print(f"  build_status / chain_stability 均为 {PENDING}，待批跑后回填")
    return 0


if __name__ == "__main__":
    sys.exit(main())
