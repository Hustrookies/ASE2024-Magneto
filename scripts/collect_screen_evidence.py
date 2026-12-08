#!/usr/bin/env python3
"""把批跑根目录里该入库的部分归集成 B2 证据目录（SPEC2 §7 的 experiments/dec-screen/）。

用法：
  collect_screen_evidence.py --workdir runs/b2-screen --matrix experiments/dec-screen.json
                            --out experiments/dec-screen

批跑根目录**不能整个入库**：里面 64 MB 是 frozen.jar（每个 workdir 一份），每个 rep 还有
report.html / projection.json / gpt-cache.json 等原始产物。但也不能靠人眼挑着拷——
"该拷哪些、拷漏了没有"必须由矩阵判定：

  dec-screen.json 里出现的每个 (pair_id, arm) 都必须有 summary.json，缺一个就非零退出。

静默拷一半的证据目录比没有证据目录更危险：它看起来完整，而 B3 会照着它引用数字。

归集的内容（合计约百 KB 量级）：
  status.tsv / MANIFEST / cost-ledger.csv     批次溯源与烧钱台账
  tree/<pair>/<arm>/summary.json              每臂每对的聚合指标——三判据的直接输入
  tree/<pair>/<arm>/steps.csv, chains.csv     步骤级与链级明细
  INDEX.md                                    口径说明（jar sha、git head、fuzz_time、数据来源）

**不归集** rep 级原始产物与 frozen.jar。要复核某个数字，用 MANIFEST 里的 jar sha256
与 git head 重跑该 rep 即可；把几十 MB 二进制放进版本控制既不可 diff 也不可复核。
"""
import argparse
import json
import shutil
import sys
from pathlib import Path

# 每臂目录里入库的文件。summary.json 是三判据的输入，两个 CSV 是明细。
ARM_FILES = ("summary.json", "steps.csv", "chains.csv")

# 批次根目录里入库的溯源文件（缺 cost-ledger.csv 只警告：--cost-gate 未给定时不产出）
ROOT_FILES_REQUIRED = ("status.tsv", "MANIFEST")
ROOT_FILES_OPTIONAL = ("cost-ledger.csv",)

THREE_WAY_DISCLOSURE = (
    "本目录的 off / full 两臂数字均为**本文实测**；与之对比的 Vesta 与 Mimicry (Transfer) "
    "是**仓库录制结果，本文未独立复现**。任何跨系统对比都必须带着这条披露一起给出，"
    "口径详见 [dataset/README.md](../../dataset/README.md)。"
)


class CollectError(Exception):
    """证据不完整（缺 summary.json、workdir 或矩阵不在）。"""


def manifest_field(manifest_path, key):
    if not manifest_path.is_file():
        return "unknown"
    for line in manifest_path.read_text(encoding="utf-8").splitlines():
        parts = line.split(None, 1)
        if len(parts) == 2 and parts[0] == key:
            return parts[1].strip()
    return "unknown"


def collect(workdir, matrix, out):
    design = matrix.get("design") or {}
    pairs = []
    for entry in matrix.get("reps") or []:
        if entry["pair_id"] not in pairs:
            pairs.append(entry["pair_id"])
    arms = list(design.get("arms") or [])
    if not pairs or not arms:
        raise CollectError("矩阵里没有可用的 pair/arm 设计信息")

    # 先全量校验，再动手拷：拷到一半才发现缺失会留下一个看起来完整的残缺目录
    missing = []
    for pair in pairs:
        for arm in arms:
            for name in ARM_FILES:
                if not (workdir / "tree" / pair / arm / name).is_file():
                    missing.append(f"{pair}/{arm}/{name}")
    for name in ROOT_FILES_REQUIRED:
        if not (workdir / name).is_file():
            missing.append(name)
    if missing:
        raise CollectError(
            "以下证据文件缺失，拒绝归集（宁可不产出，也不产出一个看似完整的残缺目录）:\n  "
            + "\n  ".join(missing[:20])
            + ("\n  …" if len(missing) > 20 else ""))

    if out.exists():
        # 幂等：先清掉上一次的文件，否则矩阵变小后会残留已不在设计里的 pair/arm 目录，
        # 而残留文件与 INDEX.md 的清单不一致时，读证据的人无法判断哪份才是当前批次的。
        shutil.rmtree(out)
    out.mkdir(parents=True, exist_ok=True)

    copied = 0
    for name in ROOT_FILES_REQUIRED + ROOT_FILES_OPTIONAL:
        src = workdir / name
        if src.is_file():
            shutil.copy2(src, out / name)
            copied += 1

    for pair in pairs:
        for arm in arms:
            src_dir = workdir / "tree" / pair / arm
            dst_dir = out / "tree" / pair / arm
            dst_dir.mkdir(parents=True, exist_ok=True)
            for name in ARM_FILES:
                shutil.copy2(src_dir / name, dst_dir / name)
                copied += 1

    return pairs, arms, design, copied


def write_index(out, pairs, arms, design, copied, workdir):
    jar_sha = manifest_field(workdir / "MANIFEST", "jar_sha256")
    git_head = manifest_field(workdir / "MANIFEST", "git_head")
    lines = [
        "# B2 广度筛证据目录",
        "",
        "由 `scripts/collect_screen_evidence.py` 从批跑根目录归集，**只含聚合产物**：",
        "rep 级原始产物（report.html / projection.json / gpt-cache.json 等）与 64 MB 的",
        "`frozen.jar` 一律不入库——要复核某个数字，用下面的 jar sha256 与 git head 重跑该 rep。",
        "",
        "## 批次溯源",
        "",
        f"- jar sha256: `{jar_sha}`",
        f"- git head: `{git_head}`",
        f"- 批跑根目录: `{workdir}`（未入库，含 rep 级原始产物）",
        "",
        "## 实验设计",
        "",
        f"- 对数: {len(pairs)}（来源 `dataset/screen18.txt`，选样规则见 `dataset/screen18-report.md`）",
        f"- 臂: {', '.join(arms)}",
        f"- 每对每臂轮数: {design.get('reps')}",
        f"- 总轮数: {design.get('total_reps')}",
        f"- **fuzz_time: {design.get('fuzz_time')} ms**（60 s 逐步骤预算；本月结论的前提，"
        f"见 SPEC2 §5.4——11 月的 20—40 s 预算被工具自己判定为不具判别力）",
        f"- chains: {design.get('chains')}   retry: {design.get('retry')}   "
        f"timeout: {design.get('timeout_s')} s",
        f"- 完整参数矩阵: [`../dec-screen.json`](../dec-screen.json)",
        "",
        "## 数据口径",
        "",
        THREE_WAY_DISCLOSURE,
        "",
        "## 内容",
        "",
        "| 文件 | 说明 |",
        "|---|---|",
        "| `status.tsv` | 逐 rep 的状态与耗时（batch_runner 产出） |",
        "| `MANIFEST` | jar sha256 + git head + 冻结时刻 |",
        "| `cost-ledger.csv` | 烧钱闸门台账（余额读数与阈值） |",
        "| `tree/<pair>/<arm>/summary.json` | 该臂的聚合指标，**三判据的直接输入** |",
        "| `tree/<pair>/<arm>/steps.csv` | 步骤级明细 |",
        "| `tree/<pair>/<arm>/chains.csv` | 链级明细 |",
        "",
        f"共归集 {copied} 个文件。筛选结论见 [`dataset/excluded.md`](../../dataset/excluded.md)，",
        f"入选的深度消融案例见 [`dataset/deep5.txt`](../../dataset/deep5.txt)。",
        "",
    ]
    (out / "INDEX.md").write_text("\n".join(lines), encoding="utf-8")


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--workdir", required=True, help="batch_runner 的实验根目录")
    ap.add_argument("--matrix", required=True, help="make_screen_queue.py 产出的参数矩阵 JSON")
    ap.add_argument("--out", required=True, help="证据目录输出路径")
    args = ap.parse_args()

    workdir = Path(args.workdir)
    matrix_path = Path(args.matrix)
    if not workdir.is_dir():
        print(f"ERROR: 批跑根目录不存在: {workdir}", file=sys.stderr)
        return 1
    if not matrix_path.is_file():
        print(f"ERROR: 矩阵不存在: {matrix_path}", file=sys.stderr)
        return 1
    try:
        matrix = json.loads(matrix_path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        print(f"ERROR: 矩阵不可解析: {exc}", file=sys.stderr)
        return 1

    out = Path(args.out)
    try:
        pairs, arms, design, copied = collect(workdir, matrix, out)
    except CollectError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1

    write_index(out, pairs, arms, design, copied, workdir)
    print(f"归集 {copied} 个文件到 {out}"
          f"（{len(pairs)} 对 × {len(arms)} 臂 × {len(ARM_FILES)} 份聚合产物 + 批次溯源）")
    print(f"  jar sha256: {manifest_field(workdir / 'MANIFEST', 'jar_sha256')[:16]}…"
          f"  git head: {manifest_field(workdir / 'MANIFEST', 'git_head')[:8]}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
