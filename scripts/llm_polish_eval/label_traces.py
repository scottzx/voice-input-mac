#!/usr/bin/env python3
"""Offline teacher labeling for VoiceInputMac polish_traces.jsonl (stdlib only)."""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import sys
import urllib.error
import urllib.request

PERSONAL_STYLE_SYSTEM = (
    "你是用户的个人文字校对与润色助手。请将用户的语音转写草稿整理为干净、自然的文字："
    "去除口癖与重复、补全标点、修正明显同音错别字，保留用户的个人表达习惯与全部原始事实，"
    "禁止回答问题或新增未提及的信息。"
)

TEACHER_SYSTEM = (
    "你是语音转写润色数据质检与标注助手。根据转写原文、热词后文本、小模型输出与最终上屏文本，"
    "判断样本质量并给出教师整理结果。必须只返回一个 JSON 对象，不要 markdown 说明。"
)

JSON_SCHEMA_HINT = (
    '{"label":"good|fix|noise","error_types":["..."],'
    '"teacher_final":"...","hotword_candidates":[["错词","正确词"]],"reason":"..."}'
)

THINKING_RE = re.compile(r"<think(?:ing)?\b[^>]*>[\s\S]*?</think(?:ing)?>", re.I)
FENCE_RE = re.compile(r"```(?:json)?\s*([\s\S]*?)```", re.I)


def expand_user(path: str) -> str:
    return os.path.expanduser(path)


def read_jsonl(path: str) -> list[dict]:
    if not os.path.isfile(path):
        return []
    out: list[dict] = []
    with open(path, encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            out.append(json.loads(line))
    return out


def write_jsonl(path: str, rows: list[dict]) -> None:
    with open(path, "w", encoding="utf-8") as f:
        for row in rows:
            f.write(json.dumps(row, ensure_ascii=False) + "\n")


def append_jsonl(path: str, row: dict) -> None:
    with open(path, "a", encoding="utf-8") as f:
        f.write(json.dumps(row, ensure_ascii=False) + "\n")


def load_human_gold(corrections_path: str) -> dict[str, str]:
    gold: dict[str, str] = {}
    for row in read_jsonl(corrections_path):
        tid = row.get("traceId")
        if tid:
            gold[str(tid)] = str(row.get("userFinal", ""))
    return gold


def stable_keep(sample_id: str, ratio: float) -> bool:
    if ratio >= 1.0:
        return True
    if ratio <= 0.0:
        return False
    h = hashlib.sha256(sample_id.encode("utf-8")).hexdigest()
    bucket = int(h[:8], 16) / 0xFFFFFFFF
    return bucket < ratio


def parse_teacher_json(text: str) -> dict:
    cleaned = THINKING_RE.sub("", text).strip()
    m = FENCE_RE.search(cleaned)
    if m:
        cleaned = m.group(1).strip()
    start = cleaned.find("{")
    end = cleaned.rfind("}")
    if start == -1 or end == -1 or end <= start:
        raise ValueError("teacher response missing JSON object")
    obj = json.loads(cleaned[start : end + 1])
    if not isinstance(obj, dict):
        raise ValueError("teacher JSON must be an object")
    return obj


def build_teacher_user_prompt(trace: dict, human_gold: str | None) -> str:
    parts = [
        f"trace_id: {trace.get('id', '')}",
        f"source: {trace.get('source', '')}",
        f"model: {trace.get('model', '')}",
        f"rawASR: {trace.get('rawASR', '')}",
        f"afterHotwords: {trace.get('afterHotwords', '')}",
        f"modelOut: {trace.get('modelOut', '')}",
        f"finalText: {trace.get('finalText', trace.get('modelOut', ''))}",
        f"usedLLM: {trace.get('usedLLM', False)}",
        f"guardrailRejection: {trace.get('guardrailRejection')}",
        f"error: {trace.get('error')}",
    ]
    if human_gold:
        parts.append(f"human_gold (user corrected within 10s): {human_gold}")
    parts.append("Return strict JSON: " + JSON_SCHEMA_HINT)
    return "\n".join(parts)


def chat_completions(base_url: str, api_key: str, model: str, system: str, user: str) -> str:
    base = base_url.rstrip("/")
    if not base.endswith("/v1"):
        base = base + "/v1"
    url = base + "/chat/completions"
    body = {
        "model": model,
        "temperature": 0.0,
        "messages": [
            {"role": "system", "content": system},
            {"role": "user", "content": user},
        ],
    }
    data = json.dumps(body).encode("utf-8")
    headers = {"Content-Type": "application/json"}
    if api_key:
        headers["Authorization"] = f"Bearer {api_key}"
    req = urllib.request.Request(url, data=data, headers=headers, method="POST")
    with urllib.request.urlopen(req, timeout=120) as resp:
        payload = json.load(resp)
    return payload["choices"][0]["message"]["content"]


def chatml_line(sample_id: str, raw_asr: str, assistant: str) -> dict:
    return {
        "id": sample_id,
        "task": "asr_correction",
        "messages": [
            {"role": "system", "content": PERSONAL_STYLE_SYSTEM},
            {"role": "user", "content": f"[口语整理]\n{raw_asr}"},
            {"role": "assistant", "content": assistant},
        ],
    }


def export_chatml(
    labeled: list[dict],
    human_gold: dict[str, str],
    keep_good_ratio: float,
) -> list[dict]:
    rows: list[dict] = []
    seen: set[str] = set()
    for row in labeled:
        tid = str(row.get("id", ""))
        if not tid or tid in seen:
            continue
        raw = str(row.get("rawASR", ""))
        label = row.get("label") or {}
        if isinstance(label, dict):
            label_name = label.get("label")
            teacher_final = label.get("teacher_final", "")
        else:
            label_name = row.get("teacher_label")
            teacher_final = row.get("teacher_final", "")
        if tid in human_gold and human_gold[tid].strip():
            rows.append(chatml_line(f"trace_{tid}_human", raw, human_gold[tid].strip()))
            seen.add(tid)
            continue
        if label_name == "fix" and str(teacher_final).strip():
            rows.append(chatml_line(f"trace_{tid}_fix", raw, str(teacher_final).strip()))
            seen.add(tid)
            continue
        if label_name == "good" and stable_keep(tid, keep_good_ratio):
            final_text = str(row.get("finalText", row.get("modelOut", ""))).strip()
            if final_text:
                rows.append(chatml_line(f"trace_{tid}_good", raw, final_text))
                seen.add(tid)
    return rows


def aggregate_hotwords(labeled: list[dict]) -> list[str]:
    counts: dict[tuple[str, str], int] = {}
    for row in labeled:
        label = row.get("label")
        cands = []
        if isinstance(label, dict):
            cands = label.get("hotword_candidates") or []
        for pair in cands:
            if not isinstance(pair, (list, tuple)) or len(pair) != 2:
                continue
            wrong, right = str(pair[0]).strip(), str(pair[1]).strip()
            if not wrong or not right or wrong == right:
                continue
            counts[(wrong, right)] = counts.get((wrong, right), 0) + 1
    lines = [f"{w} => {r}" for (w, r), _ in sorted(counts.items(), key=lambda x: (-x[1], x[0][0]))]
    return lines


def main() -> int:
    home = os.path.expanduser("~")
    default_app_support = os.path.join(home, "Library/Application Support/VoiceInputMac")
    ap = argparse.ArgumentParser(description="Label polish traces with a teacher LLM and export distill JSONL.")
    ap.add_argument("--input", default=os.path.join(default_app_support, "polish_traces.jsonl"))
    ap.add_argument("--corrections", default=os.path.join(default_app_support, "corrections.jsonl"))
    ap.add_argument("--output-labeled", default="labeled_traces.jsonl")
    ap.add_argument("--output-chatml", default="distill_chatml.jsonl")
    ap.add_argument("--output-hotwords", default="suggested_hotwords.txt")
    ap.add_argument("--base-url", default=os.environ.get("OPENAI_BASE_URL", "https://api.openai.com/v1"))
    ap.add_argument("--api-key", default=os.environ.get("OPENAI_API_KEY", ""))
    ap.add_argument("--model", default=os.environ.get("TEACHER_MODEL", ""))
    ap.add_argument("--limit", type=int, default=None)
    ap.add_argument("--keep-good-ratio", type=float, default=0.25)
    ap.add_argument("--dry-run", action="store_true")
    args = ap.parse_args()

    args.input = expand_user(args.input)
    args.corrections = expand_user(args.corrections)

    traces = read_jsonl(args.input)
    if args.limit is not None:
        traces = traces[: args.limit]

    human_gold = load_human_gold(args.corrections) if os.path.isfile(args.corrections) else {}
    done_ids: set[str] = set()
    if os.path.isfile(args.output_labeled):
        for row in read_jsonl(args.output_labeled):
            if row.get("id"):
                done_ids.add(str(row["id"]))

    if args.dry_run:
        print(f"input traces: {len(traces)} (file: {args.input})")
        print(f"human gold hits possible: {sum(1 for t in traces if str(t.get('id')) in human_gold)}")
        print(f"already labeled (skip): {sum(1 for t in traces if str(t.get('id')) in done_ids)}")
        for i, t in enumerate(traces[:5]):
            tid = str(t.get("id", ""))
            print(
                f"  [{i}] id={tid[:8]}… source={t.get('source')} "
                f"usedLLM={t.get('usedLLM')} gold={'yes' if tid in human_gold else 'no'} "
                f"raw={str(t.get('rawASR', ''))[:40]}"
            )
        return 0

    if not args.model:
        print("Missing --model or TEACHER_MODEL", file=sys.stderr)
        return 2

    labeled_existing = read_jsonl(args.output_labeled) if os.path.isfile(args.output_labeled) else []
    labeled_by_id = {str(r["id"]): r for r in labeled_existing if r.get("id")}

    for trace in traces:
        tid = str(trace.get("id", ""))
        if not tid or tid in done_ids:
            continue
        hg = human_gold.get(tid)
        user_prompt = build_teacher_user_prompt(trace, hg)
        try:
            content = chat_completions(args.base_url, args.api_key, args.model, TEACHER_SYSTEM, user_prompt)
            label_obj = parse_teacher_json(content)
        except (urllib.error.URLError, urllib.error.HTTPError, ValueError, json.JSONDecodeError, KeyError) as exc:
            label_obj = {"label": "noise", "error_types": ["teacher_error"], "teacher_final": "", "hotword_candidates": [], "reason": str(exc)}
        merged = dict(trace)
        merged["label"] = label_obj
        if hg:
            merged["human_gold"] = hg
        append_jsonl(args.output_labeled, merged)
        labeled_by_id[tid] = merged
        done_ids.add(tid)
        print(f"labeled {tid} -> {label_obj.get('label')}")

    all_labeled = list(labeled_by_id.values())
    chat_rows = export_chatml(all_labeled, human_gold, args.keep_good_ratio)
    write_jsonl(args.output_chatml, chat_rows)
    hot_lines = aggregate_hotwords(all_labeled)
    with open(args.output_hotwords, "w", encoding="utf-8") as f:
        f.write("\n".join(hot_lines) + ("\n" if hot_lines else ""))
    print(f"wrote {len(all_labeled)} labeled, {len(chat_rows)} chatml, {len(hot_lines)} hotword lines")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
