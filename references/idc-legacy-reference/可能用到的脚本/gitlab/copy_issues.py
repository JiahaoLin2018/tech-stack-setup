#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
GitLab Issues 迁移工具
将源 GitLab A 指定 Group 下所有项目的 Issues（含标签、图片、评论）
完整迁移到目标 GitLab B 对应项目。B 端项目须已由 gitlab_copy_code.py 创建。

依赖: requests（pip install requests）
Python: 3.6+
"""

import re
import sys
import time
import mimetypes
import requests
from urllib.parse import quote, urlparse

# ==================== 配置区域 ====================
# 源 GitLab A
SRC_URL      = "http://CHANGE_ME_SRC_GITLAB_HOST"
SRC_TOKEN    = "CHANGE_ME_SRC_GITLAB_TOKEN"
SRC_GROUP_ID = 4

# 目标 GitLab B
DST_URL      = "http://CHANGE_ME_DST_GITLAB_HOST"
DST_TOKEN    = "CHANGE_ME_DST_GITLAB_TOKEN"
DST_GROUP_ID = 104

API_DELAY   = 0.3   # 每次 API 调用后等待（秒）
MAX_RETRIES = 5     # 429/5xx 最大重试次数
RETRY_WAIT  = 5     # 指数退避基数（秒）
# =================================================

SRC_HEADERS = {"PRIVATE-TOKEN": SRC_TOKEN}

# 会话级图片缓存 {abs_url: new_markdown_or_None}
_image_cache = {}

# milestone 缓存 {dst_pid: {title: id}}
_milestone_cache = {}


# ==================== 底层 HTTP ====================

def _request(method, base_url, token, path, **kwargs):
    """带 Token 认证 + 429/5xx 指数退避重试，失败返回 None"""
    url = f"{base_url}{path}"
    headers = kwargs.pop("headers", {})
    headers["PRIVATE-TOKEN"] = token
    timeout = kwargs.pop("timeout", 60)

    for attempt in range(MAX_RETRIES):
        try:
            resp = requests.request(method, url, headers=headers, timeout=timeout, **kwargs)
            if resp.status_code == 429 or (500 <= resp.status_code < 600):
                wait = RETRY_WAIT * (2 ** attempt)
                print(f"  [警告] HTTP {resp.status_code}，等待 {wait}s 后重试 ({attempt + 1}/{MAX_RETRIES})...")
                time.sleep(wait)
                continue
            return resp
        except requests.RequestException as e:
            wait = RETRY_WAIT * (2 ** attempt)
            print(f"  [错误] 请求异常: {e}，等待 {wait}s 后重试 ({attempt + 1}/{MAX_RETRIES})...")
            time.sleep(wait)

    print(f"  [错误] 请求失败，已达最大重试次数: {method} {base_url}{path}")
    return None


def src_get(path, params=None):
    resp = _request("GET", SRC_URL, SRC_TOKEN, path, params=params)
    time.sleep(API_DELAY)
    return resp


def dst_get(path, params=None):
    resp = _request("GET", DST_URL, DST_TOKEN, path, params=params)
    time.sleep(API_DELAY)
    return resp


def dst_post(path, **kwargs):
    resp = _request("POST", DST_URL, DST_TOKEN, path, **kwargs)
    time.sleep(API_DELAY)
    return resp


def dst_put(path, **kwargs):
    resp = _request("PUT", DST_URL, DST_TOKEN, path, **kwargs)
    time.sleep(API_DELAY)
    return resp


def get_pages(base_url, token, path, params=None):
    """通用分页：X-Next-Page 响应头，per_page=100，返回合并列表"""
    if params is None:
        params = {}
    params = dict(params)
    params["per_page"] = 100

    results = []
    page = 1

    while True:
        params["page"] = page
        resp = _request("GET", base_url, token, path, params=params)
        time.sleep(API_DELAY)

        if resp is None or resp.status_code != 200:
            break

        data = resp.json()
        if not data:
            break

        results.extend(data)

        next_page = resp.headers.get("X-Next-Page", "").strip()
        if not next_page:
            break
        page = int(next_page)

    return results


# ==================== Group 和项目发现 ====================

def _get_all_subgroups_src(group_id):
    """递归获取 A 端所有子组"""
    subgroups = get_pages(SRC_URL, SRC_TOKEN, f"/api/v4/groups/{group_id}/subgroups")
    all_subs = list(subgroups)
    for sg in subgroups:
        all_subs.extend(_get_all_subgroups_src(sg["id"]))
    return all_subs


def src_get_all_groups():
    """A 端：根组 + 递归子组"""
    resp = src_get(f"/api/v4/groups/{SRC_GROUP_ID}")
    if resp is None or resp.status_code != 200:
        print(f"[错误] 无法获取 A 端根组 {SRC_GROUP_ID}，请检查 SRC_URL / SRC_TOKEN / SRC_GROUP_ID 配置")
        sys.exit(1)
    root_group = resp.json()
    subgroups = _get_all_subgroups_src(SRC_GROUP_ID)
    return [root_group] + subgroups


def src_get_all_projects(groups):
    """A 端：全量项目（id 去重）"""
    seen_ids = set()
    all_projects = []
    for group in groups:
        projects = get_pages(
            SRC_URL, SRC_TOKEN,
            f"/api/v4/groups/{group['id']}/projects",
            {"include_subgroups": False},
        )
        for p in projects:
            if p["id"] not in seen_ids:
                seen_ids.add(p["id"])
                all_projects.append(p)
    return all_projects


def dst_find_project(path_with_namespace_b):
    """B 端：GET /api/v4/projects/{encoded-path}，404 返回 None"""
    encoded = quote(path_with_namespace_b, safe="")
    resp = dst_get(f"/api/v4/projects/{encoded}")
    if resp is None or resp.status_code == 404:
        return None
    if resp.status_code != 200:
        print(f"  [警告] 查找项目 {path_with_namespace_b} 返回 {resp.status_code}")
        return None
    return resp.json()


def make_b_path(a_path_with_ns, a_root_path, b_root_path):
    """将 'a_root/sub/proj' → 'b_root/sub/proj'；无法匹配返回 None"""
    if a_path_with_ns.startswith(a_root_path + "/"):
        suffix = a_path_with_ns[len(a_root_path) + 1:]
        return b_root_path + "/" + suffix
    if a_path_with_ns == a_root_path:
        return b_root_path
    return None


# ==================== Labels ====================

def migrate_group_labels(src_gid, dst_gid):
    """从 A 组读取所有 labels → 在 B 组创建（按名称跳过已存在）"""
    src_labels = get_pages(SRC_URL, SRC_TOKEN, f"/api/v4/groups/{src_gid}/labels")
    dst_labels = get_pages(DST_URL, DST_TOKEN, f"/api/v4/groups/{dst_gid}/labels")
    dst_by_name = {lb["name"]: lb for lb in dst_labels}

    result = {}
    created = 0
    skipped = 0

    for label in src_labels:
        name = label["name"]
        if name in dst_by_name:
            result[name] = dst_by_name[name]["id"]
            skipped += 1
            continue

        resp = dst_post(f"/api/v4/groups/{dst_gid}/labels", json={
            "name": name,
            "color": label.get("color", "#428BCA"),
            "description": label.get("description", ""),
        })
        if resp and resp.status_code == 201:
            result[name] = resp.json()["id"]
            created += 1
        else:
            code = resp.status_code if resp else "None"
            print(f"    [警告] 创建 Group Label '{name}' 失败 ({code})")

    print(f"  Group Labels: 新建 {created}，跳过已存在 {skipped}")
    return result


def migrate_project_labels(src_pid, dst_pid):
    """从 A 项目读取所有 labels → 在 B 项目创建（按名称跳过已存在）"""
    src_labels = get_pages(SRC_URL, SRC_TOKEN, f"/api/v4/projects/{src_pid}/labels")
    dst_labels = get_pages(DST_URL, DST_TOKEN, f"/api/v4/projects/{dst_pid}/labels")
    dst_by_name = {lb["name"]: lb for lb in dst_labels}

    result = {}
    created = 0
    skipped = 0

    for label in src_labels:
        name = label["name"]
        if name in dst_by_name:
            result[name] = dst_by_name[name]["id"]
            skipped += 1
            continue

        resp = dst_post(f"/api/v4/projects/{dst_pid}/labels", json={
            "name": name,
            "color": label.get("color", "#428BCA"),
            "description": label.get("description", ""),
        })
        if resp and resp.status_code == 201:
            result[name] = resp.json()["id"]
            created += 1
        else:
            code = resp.status_code if resp else "None"
            print(f"    [警告] 创建项目 Label '{name}' 失败 ({code})")

    if created or skipped:
        print(f"    Labels: 新建 {created}，跳过已存在 {skipped}")
    return result


# ==================== 图片处理 ====================

def resolve_image_url(img_ref, src_project, src_project_id_map):
    """
    将三类引用统一为可直接下载的绝对 URL：
      A 类: http://A_HOST/ns/proj/uploads/hash/file  → 原样返回
      B 类: /-/project/:id/uploads/hash/file         → 通过 id_map 转为绝对 URL
      C 类: /uploads/hash/file（相对路径）            → 补充 A_HOST + 项目路径
    """
    # 已是完整绝对 URL
    if img_ref.startswith("http://") or img_ref.startswith("https://"):
        return img_ref

    # 类型 B：/-/project/:id/uploads/...
    m = re.match(r'^/-/project/(\d+)/uploads/([0-9a-f]+)/(.+)$', img_ref, re.IGNORECASE)
    if m:
        proj_id = int(m.group(1))
        if proj_id in src_project_id_map:
            ns = src_project_id_map[proj_id]["path_with_namespace"]
            return f"{SRC_URL}/{ns}/uploads/{m.group(2)}/{m.group(3)}"
        return f"{SRC_URL}{img_ref}"

    # 类型 C：以 / 开头的相对路径
    if img_ref.startswith("/"):
        return f"{SRC_URL}{img_ref}"

    # 其他：补充当前项目前缀
    pns = src_project["path_with_namespace"]
    return f"{SRC_URL}/{pns}/{img_ref}"


def download_image(url):
    """用 SRC_TOKEN 下载图片，返回 (filename, bytes, content_type)；失败返回 None"""
    try:
        resp = requests.get(url, headers=SRC_HEADERS, timeout=60, stream=True)
        if resp.status_code != 200:
            print(f"    [警告] 下载图片失败 ({resp.status_code}): {url}")
            return None

        content_type = resp.headers.get("Content-Type", "application/octet-stream").split(";")[0].strip()
        filename = url.rstrip("/").split("/")[-1]
        if not filename:
            ext = mimetypes.guess_extension(content_type) or ".bin"
            filename = f"image{ext}"

        return filename, resp.content, content_type
    except Exception as e:
        print(f"    [警告] 下载图片异常: {e} | URL: {url}")
        return None


def upload_image_to_b(dst_pid, filename, data, content_type):
    """
    POST /api/v4/projects/:id/uploads（multipart）
    返回 API 响应中的 markdown 字段，例如 "![file](/uploads/hash/file)"；失败返回 None
    """
    resp = dst_post(
        f"/api/v4/projects/{dst_pid}/uploads",
        files={"file": (filename, data, content_type)},
    )
    if resp and resp.status_code == 201:
        return resp.json().get("markdown")
    code = resp.status_code if resp else "None"
    body = resp.text[:200] if resp else ""
    print(f"    [警告] 上传图片失败 ({code}): {filename}  {body}")
    return None


def _extract_url_from_markdown(md_str):
    """从 '![alt](url)' 中提取 url 部分"""
    m = re.search(r'\(([^)]+)\)\s*$', md_str)
    return m.group(1) if m else None


def rewrite_images(text, src_project, dst_pid, src_project_id_map):
    """
    在 text 中查找所有 A 端图片引用（Markdown 图片 + HTML img 标签），
    对每个图片：resolve → download → upload → 替换原引用。
    上传失败则保留原 A 端 URL（不中断迁移）。
    返回 (新 text, images_ok, images_fail)
    """
    if not text:
        return text, 0, 0

    src_host = urlparse(SRC_URL).netloc
    images_ok = 0
    images_fail = 0

    # Markdown 图片: groups = (prefix "![alt](", url, suffix ")")
    md_img_pat = re.compile(r'(!\[[^\]]*\]\()([^)\s]+)(\))', re.IGNORECASE)
    # HTML img src: groups = (prefix, url, suffix)
    html_img_pat = re.compile(r'(<img[^>]+src=["\'])([^"\']+)(["\'][^>]*>)', re.IGNORECASE)

    def is_src_image(url_ref):
        """判断是否为 A 端图片引用"""
        if url_ref.startswith("http://") or url_ref.startswith("https://"):
            return src_host in url_ref
        return url_ref.startswith("/")

    # 收集所有唯一的 URL 引用
    all_url_refs = set()
    for m in md_img_pat.finditer(text):
        if is_src_image(m.group(2)):
            all_url_refs.add(m.group(2))
    for m in html_img_pat.finditer(text):
        if is_src_image(m.group(2)):
            all_url_refs.add(m.group(2))

    # 为每个唯一 URL 下载并上传（命中缓存则复用）
    url_new_md_map = {}  # url_ref -> new_markdown (str) or None

    for url_ref in all_url_refs:
        abs_url = resolve_image_url(url_ref, src_project, src_project_id_map)

        if abs_url in _image_cache:
            new_md = _image_cache[abs_url]
        else:
            result = download_image(abs_url)
            if result is None:
                new_md = None
            else:
                fname, data, ctype = result
                new_md = upload_image_to_b(dst_pid, fname, data, ctype)
            _image_cache[abs_url] = new_md

        url_new_md_map[url_ref] = new_md
        if new_md:
            images_ok += 1
        else:
            images_fail += 1

    # 替换 Markdown 图片：用上传后的完整 markdown 替换原引用
    def replace_md(m):
        url_ref = m.group(2)
        new_md = url_new_md_map.get(url_ref)
        if new_md:
            return new_md
        return m.group(0)

    # 替换 HTML img：从新 markdown 中提取 URL
    def replace_html(m):
        url_ref = m.group(2)
        new_md = url_new_md_map.get(url_ref)
        if new_md:
            new_url = _extract_url_from_markdown(new_md) or url_ref
            return m.group(1) + new_url + m.group(3)
        return m.group(0)

    new_text = md_img_pat.sub(replace_md, text)
    new_text = html_img_pat.sub(replace_html, new_text)

    return new_text, images_ok, images_fail


# ==================== Issues 和 Notes ====================

def attribution_header_issue(issue):
    """返回 Issue 归因注释头"""
    author = issue.get("author", {}).get("username", "unknown")
    created_at = issue.get("created_at", "")[:19].replace("T", " ")
    return (
        f"> 📋 迁移自 {SRC_URL}，原作者: @{author}，创建时间: {created_at}\n\n"
        f"---\n\n"
    )


def attribution_header_note(note):
    """返回 Note 归因注释头"""
    author = note.get("author", {}).get("username", "unknown")
    created_at = note.get("created_at", "")[:19].replace("T", " ")
    return f"> 💬 原评论作者: @{author}，时间: {created_at}\n\n"


def _find_or_create_milestone(dst_pid, title):
    """在 B 端项目查找或创建 milestone，返回其 id；失败返回 None"""
    if dst_pid not in _milestone_cache:
        milestones = get_pages(DST_URL, DST_TOKEN, f"/api/v4/projects/{dst_pid}/milestones")
        _milestone_cache[dst_pid] = {ms["title"]: ms["id"] for ms in milestones}

    if title in _milestone_cache[dst_pid]:
        return _milestone_cache[dst_pid][title]

    resp = dst_post(f"/api/v4/projects/{dst_pid}/milestones", json={"title": title})
    if resp and resp.status_code == 201:
        mid = resp.json()["id"]
        _milestone_cache[dst_pid][title] = mid
        return mid

    print(f"    [警告] 创建 Milestone '{title}' 失败")
    return None


def migrate_project_issues(src_project, dst_project, src_project_id_map):
    """
    迁移单个项目的所有 Issues + Notes + 图片。
    1. 按 created_at 升序获取 A 项目所有 Issues
    2. 处理描述（rewrite_images），创建 Issue，关闭已关闭的 Issue
    3. 迁移该 Issue 的所有 Notes（rewrite_images + 归因头）
    返回 {issues_ok, issues_fail, notes_ok, notes_fail, images_ok, images_fail}
    """
    src_pid = src_project["id"]
    dst_pid = dst_project["id"]

    stats = {
        "issues_ok": 0, "issues_fail": 0,
        "notes_ok": 0, "notes_fail": 0,
        "images_ok": 0, "images_fail": 0,
    }

    issues = get_pages(
        SRC_URL, SRC_TOKEN,
        f"/api/v4/projects/{src_pid}/issues",
        {"state": "all", "order_by": "created_at", "sort": "asc"},
    )

    for issue in issues:
        iid     = issue["iid"]
        title   = issue.get("title", "（无标题）")
        state   = issue.get("state", "opened")
        labels  = issue.get("labels", [])
        milestone = (issue.get("milestone") or {})
        milestone_title = milestone.get("title")

        # 处理描述中的图片
        desc = issue.get("description") or ""
        desc, img_ok, img_fail = rewrite_images(desc, src_project, dst_pid, src_project_id_map)
        stats["images_ok"]   += img_ok
        stats["images_fail"] += img_fail

        full_desc = attribution_header_issue(issue) + desc

        create_payload = {
            "title":       title,
            "description": full_desc,
            "labels":      ",".join(labels),
        }

        if milestone_title:
            mid = _find_or_create_milestone(dst_pid, milestone_title)
            if mid:
                create_payload["milestone_id"] = mid

        # 创建 Issue
        resp = dst_post(f"/api/v4/projects/{dst_pid}/issues", json=create_payload)
        if not resp or resp.status_code not in (200, 201):
            code = resp.status_code if resp else "None"
            body = resp.text[:200] if resp else ""
            print(f"    [错误] 创建 Issue #{iid} '{title}' 失败 ({code}): {body}")
            stats["issues_fail"] += 1
            continue

        new_issue = resp.json()
        new_iid   = new_issue["iid"]
        stats["issues_ok"] += 1

        # 关闭已关闭的 Issue
        if state == "closed":
            close_resp = dst_put(
                f"/api/v4/projects/{dst_pid}/issues/{new_iid}",
                json={"state_event": "close"},
            )
            if not close_resp or close_resp.status_code not in (200, 201):
                code = close_resp.status_code if close_resp else "None"
                print(f"    [警告] 关闭 Issue #{new_iid} 失败 ({code})")

        # 迁移 Notes（跳过系统注释，按时间升序）
        notes = get_pages(
            SRC_URL, SRC_TOKEN,
            f"/api/v4/projects/{src_pid}/issues/{iid}/notes",
            {"order_by": "created_at", "sort": "asc"},
        )

        for note in notes:
            if note.get("system", False):
                continue

            body = note.get("body") or ""
            body, n_ok, n_fail = rewrite_images(body, src_project, dst_pid, src_project_id_map)
            stats["images_ok"]   += n_ok
            stats["images_fail"] += n_fail

            full_body = attribution_header_note(note) + body

            note_resp = dst_post(
                f"/api/v4/projects/{dst_pid}/issues/{new_iid}/notes",
                json={"body": full_body},
            )
            if note_resp and note_resp.status_code in (200, 201):
                stats["notes_ok"] += 1
            else:
                code = note_resp.status_code if note_resp else "None"
                print(f"    [错误] 创建 Note 失败 ({code})，Issue #{new_iid}")
                stats["notes_fail"] += 1

    return stats


# ==================== main() ====================

def main():
    print("=" * 60)
    print("GitLab Issues 迁移工具")
    print("=" * 60)
    print(f"  源 GitLab  : {SRC_URL}  (Group ID: {SRC_GROUP_ID})")
    print(f"  目标 GitLab: {DST_URL}  (Group ID: {DST_GROUP_ID})")
    print()

    # ── Phase 1: 发现 A 端所有 Groups / Projects ──────────────
    print("[Phase 1] 发现 A 端所有 Groups 和 Projects...")
    src_groups = src_get_all_groups()
    print(f"  发现 {len(src_groups)} 个 Group（含根组）")

    src_projects = src_get_all_projects(src_groups)
    print(f"  发现 {len(src_projects)} 个 Project")

    src_project_id_map = {p["id"]: p for p in src_projects}

    # ── Phase 2: 获取 A/B 根组路径，匹配 B 端项目 ─────────────
    print()
    print("[Phase 2] 获取 A/B 根组路径，匹配 B 端项目...")

    src_root_resp = src_get(f"/api/v4/groups/{SRC_GROUP_ID}")
    dst_root_resp = dst_get(f"/api/v4/groups/{DST_GROUP_ID}")

    if src_root_resp is None or src_root_resp.status_code != 200:
        print("[错误] 无法获取 A 端根组信息，终止。")
        sys.exit(1)
    if dst_root_resp is None or dst_root_resp.status_code != 200:
        print("[错误] 无法获取 B 端根组信息，终止。")
        sys.exit(1)

    a_root_path = src_root_resp.json()["full_path"]
    b_root_path = dst_root_resp.json()["full_path"]
    print(f"  A 端根路径: {a_root_path}")
    print(f"  B 端根路径: {b_root_path}")

    project_pairs = []   # [(src_project, dst_project)]
    not_found     = []

    for src_proj in src_projects:
        a_path = src_proj["path_with_namespace"]
        b_path = make_b_path(a_path, a_root_path, b_root_path)

        if b_path is None:
            print(f"  [警告] 无法计算 B 端路径：{a_path}，跳过")
            not_found.append(a_path)
            continue

        dst_proj = dst_find_project(b_path)
        if dst_proj is None:
            print(f"  [警告] B 端未找到项目 {b_path}（对应 A 端 {a_path}），跳过")
            not_found.append(a_path)
        else:
            project_pairs.append((src_proj, dst_proj))

    print(f"  成功匹配 {len(project_pairs)} 个项目，{len(not_found)} 个未匹配")

    if not project_pairs:
        print("[错误] 没有可迁移的项目，终止。")
        sys.exit(1)

    # ── Phase 3: 迁移 Group Labels ────────────────────────────
    print()
    print("[Phase 3] 迁移 Group Labels（A→B）...")
    migrate_group_labels(SRC_GROUP_ID, DST_GROUP_ID)

    # ── Phase 4: 迁移 Project Labels ──────────────────────────
    print()
    print(f"[Phase 4] 迁移 Project Labels（共 {len(project_pairs)} 个项目）...")
    for i, (src_proj, dst_proj) in enumerate(project_pairs, 1):
        pname = src_proj["path_with_namespace"]
        print(f"  [{i}/{len(project_pairs)}] {pname}")
        migrate_project_labels(src_proj["id"], dst_proj["id"])

    # ── Phase 5: 统计汇总，单次确认 ───────────────────────────
    print()
    print("[Phase 5] 统计待迁移内容...")

    issue_count_map = {}
    total_issues = 0

    for src_proj, _ in project_pairs:
        src_pid = src_proj["id"]
        resp = src_get(
            f"/api/v4/projects/{src_pid}/issues",
            params={"state": "all", "per_page": 1, "page": 1},
        )
        count = int(resp.headers.get("X-Total", 0)) if resp and resp.status_code == 200 else 0
        issue_count_map[src_pid] = count
        total_issues += count

    print(f"  待迁移项目数 : {len(project_pairs)}")
    print(f"  待迁移 Issue 总数: {total_issues}")
    print()
    print("  项目清单（A → B）:")
    for i, (src_proj, dst_proj) in enumerate(project_pairs, 1):
        count = issue_count_map.get(src_proj["id"], 0)
        print(f"    {i:>3}. {src_proj['path_with_namespace']} → {dst_proj['path_with_namespace']} ({count} Issues)")

    print()
    confirm = input("  输入 'yes' 开始迁移: ").strip()
    if confirm != "yes":
        print("  已取消迁移。")
        return

    # ── Phase 6: 逐项目迁移 Issues + Notes + 图片 ─────────────
    print()
    print(f"[Phase 6] 开始迁移（共 {len(project_pairs)} 个项目）...")

    total_stats = {
        "issues_ok": 0, "issues_fail": 0,
        "notes_ok": 0, "notes_fail": 0,
        "images_ok": 0, "images_fail": 0,
    }

    for i, (src_proj, dst_proj) in enumerate(project_pairs, 1):
        src_name = src_proj["path_with_namespace"]
        dst_name = dst_proj["path_with_namespace"]
        count    = issue_count_map.get(src_proj["id"], 0)
        print(f"\n  [{i}/{len(project_pairs)}] {src_name} → {dst_name}（{count} Issues）")

        if count == 0:
            print("    跳过（无 Issues）")
            continue

        stats = migrate_project_issues(src_proj, dst_proj, src_project_id_map)

        for k in total_stats:
            total_stats[k] += stats[k]

        print(f"    Issues: 成功 {stats['issues_ok']}  失败 {stats['issues_fail']}")
        print(f"    Notes : 成功 {stats['notes_ok']}  失败 {stats['notes_fail']}")
        print(f"    图片  : 成功 {stats['images_ok']}  失败 {stats['images_fail']}")

    # ── Phase 7: 最终汇总 ─────────────────────────────────────
    print()
    print("=" * 60)
    print("[Phase 7] 最终汇总")
    print("=" * 60)
    print(f"  Issues — 成功: {total_stats['issues_ok']}  失败: {total_stats['issues_fail']}")
    print(f"  Notes  — 成功: {total_stats['notes_ok']}  失败: {total_stats['notes_fail']}")
    print(f"  图片   — 成功: {total_stats['images_ok']}  失败: {total_stats['images_fail']}")
    print("=" * 60)


if __name__ == "__main__":
    main()
