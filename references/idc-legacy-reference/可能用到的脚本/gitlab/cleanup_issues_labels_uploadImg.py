#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
GitLab 批量清理工具
批量删除指定 Group（含所有子组）下所有项目的 Issues 和 Labels（含 Group 级别 Labels）。
删除前扫描 Issue 描述及评论中的图片链接，生成清理报告（删除前快照）。
删除后自动生成 Rails Runner 脚本，在 GitLab 服务器上执行可清理遗留的孤立上传文件。

核心说明：
  GitLab v10+ 启用 Hashed Storage，Issue 附件以 model_type='Project' /
  uploader='FileUploader' 存储于 uploads 表。通过 API 删除 Issue 时不会
  级联删除对应的 Upload 记录和磁盘文件，必须通过 Upload#destroy 触发
  CarrierWave 的 after_destroy 回调才能同步删除磁盘文件。
  本工具在删除完成后会生成 Rails Runner 脚本，将其上传至 GitLab 服务器执行即可。

依赖: requests（pip install requests）
Python: 3.6+
"""

import re
import sys
import time
import requests
from datetime import datetime
from urllib.parse import urlparse

# ==================== 配置区域 ====================
GITLAB_URL    = "http://CHANGE_ME_GITLAB_HOST"         # 末尾不加斜杠
PRIVATE_TOKEN = "CHANGE_ME_GITLAB_OWNER_TOKEN"         # Owner 权限 Token
GROUP_ID      = 104                             # 顶层 Group ID（数字）

_ts = datetime.now().strftime('%Y%m%d_%H%M%S')
REPORT_FILE       = f"gitlab_image_cleanup_report_{_ts}.md"
RAILS_SCRIPT_FILE = f"gitlab_upload_cleanup_{_ts}.rb"

API_DELAY   = 0.2  # 每次 API 调用后等待（秒）
MAX_RETRIES = 5    # 429/5xx 最大重试次数
RETRY_WAIT  = 5    # 初始重试等待（指数退避基数，秒）
# =================================================

HEADERS = {"PRIVATE-TOKEN": PRIVATE_TOKEN}


# ==================== 底层 HTTP ====================

def _request(method, path, **kwargs):
    """带 Token 认证 + 429/5xx 指数退避重试，失败返回 None"""
    url = f"{GITLAB_URL}{path}"
    if "headers" not in kwargs:
        kwargs["headers"] = HEADERS
    else:
        kwargs["headers"].update(HEADERS)

    for attempt in range(MAX_RETRIES):
        try:
            resp = requests.request(method, url, timeout=30, **kwargs)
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

    print(f"  [错误] 请求失败，已达最大重试次数: {method} {path}")
    return None


def api_get(path, params=None):
    resp = _request("GET", path, params=params)
    time.sleep(API_DELAY)
    return resp


def api_delete(path):
    resp = _request("DELETE", path)
    time.sleep(API_DELAY)
    if resp is None:
        return False
    if resp.status_code in (204, 404):
        return True
    print(f"  [错误] DELETE {path} 返回 {resp.status_code}: {resp.text[:200]}")
    return False


# ==================== 分页 ====================

def get_all_pages(path, params=None):
    """使用 X-Next-Page 响应头循环分页，返回合并后的完整列表"""
    if params is None:
        params = {}
    params = dict(params)
    params["per_page"] = 100

    results = []
    page = 1

    while True:
        params["page"] = page
        resp = api_get(path, params=params)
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

def get_all_subgroups(group_id):
    """递归获取所有子组，返回扁平列表"""
    subgroups = get_all_pages(f"/api/v4/groups/{group_id}/subgroups")
    all_subgroups = list(subgroups)
    for sg in subgroups:
        all_subgroups.extend(get_all_subgroups(sg["id"]))
    return all_subgroups


def get_all_groups(root_id):
    """返回 [根组] + 所有递归子组"""
    resp = api_get(f"/api/v4/groups/{root_id}")
    if resp is None or resp.status_code != 200:
        print(f"[错误] 无法获取根 Group {root_id} 信息，请检查 GITLAB_URL / PRIVATE_TOKEN / GROUP_ID 配置")
        sys.exit(1)
    root_group = resp.json()
    subgroups = get_all_subgroups(root_id)
    return [root_group] + subgroups


def get_projects_in_group(gid):
    """获取 Group 直属项目列表（不含子组项目）"""
    return get_all_pages(f"/api/v4/groups/{gid}/projects", {"include_subgroups": False})


def get_all_projects(all_groups):
    """遍历所有 Group，按 ID 去重，返回全量项目列表"""
    seen_ids = set()
    all_projects = []
    for group in all_groups:
        for p in get_projects_in_group(group["id"]):
            if p["id"] not in seen_ids:
                seen_ids.add(p["id"])
                all_projects.append(p)
    return all_projects


# ==================== Issues ====================

def get_all_issues(project_id):
    """获取项目全部 Issues（包括已关闭）"""
    return get_all_pages(f"/api/v4/projects/{project_id}/issues", {"state": "all"})


def get_issue_notes(pid, issue_iid):
    """获取某条 Issue 的全部评论"""
    return get_all_pages(f"/api/v4/projects/{pid}/issues/{issue_iid}/notes")


def delete_all_issues(project):
    """
    逐个删除项目所有 Issues。
    优先使用 project['_issues'] 缓存，避免重复请求。
    返回 {deleted, failed}
    """
    pid   = project["id"]
    pname = project["path_with_namespace"]

    issues = project.get("_issues") or get_all_issues(pid)

    deleted = 0
    failed  = 0

    for issue in issues:
        iid = issue["iid"]
        if api_delete(f"/api/v4/projects/{pid}/issues/{iid}"):
            deleted += 1
        else:
            failed += 1
            print(f"    [错误] 删除 Issue #{iid} 失败 (项目: {pname})")

    return {"deleted": deleted, "failed": failed}


# ==================== 图片扫描（只读）====================

def extract_image_urls(text):
    """
    从文本中提取所有上传图片的访问 URL，返回 set。

    处理三类链接：
    - 类型 A：完整 URL    http://gitlab.host/ns/proj/uploads/<hash>/<file>
    - 类型 B：项目 ID     /-/project/<id>/uploads/<hash>/<file>
    - 类型 C：Markdown    ![alt](/ns/proj/uploads/<hash>/<file>)

    说明：
      GitLab v10+ 使用 Hashed Storage，Issue 附件实际存储于
      uploads/@hashed/<xx>/<yy>/<project_hash>/<secret>/<filename>，
      与 URL 中的 namespace/project 路径无对应关系。
      此函数只提取 URL 作为删除前的内容快照，不推导磁盘路径。
    """
    if not text:
        return set()

    gitlab_host = urlparse(GITLAB_URL).netloc
    urls = set()

    # 类型 A：完整绝对 URL（过滤非本站链接）
    pattern_a = re.compile(
        r'https?://' + re.escape(gitlab_host) +
        r'/[\w.\-/]+/uploads/[0-9a-f]+/[\w.\-%+]+',
        re.IGNORECASE
    )
    urls.update(pattern_a.findall(text))

    # 类型 B：/-/project/:id/uploads/hash/file → 补全为完整 URL
    pattern_b = re.compile(
        r'/-/project/\d+/uploads/[0-9a-f]+/[\w.\-%+]+',
        re.IGNORECASE
    )
    for m in pattern_b.finditer(text):
        urls.add(GITLAB_URL + m.group(0))

    # 类型 C：Markdown 相对路径 ![alt](...)
    pattern_c = re.compile(
        r'!\[[^\]]*\]\((/[^\)]+/uploads/[0-9a-f]+/[^\)]+)\)',
        re.IGNORECASE
    )
    for m in pattern_c.finditer(text):
        urls.add(GITLAB_URL + m.group(1))

    return urls


def scan_project_images(project):
    """
    扫描项目所有 Issues 的描述和评论，提取图片访问 URL。
    同时将 issues 列表缓存到 project['_issues']，供后续删除使用。
    返回 {project_path, image_urls[], issues_count, notes_count}
    """
    pid = project["id"]

    issues = get_all_issues(pid)
    project["_issues"] = issues

    image_urls  = set()
    notes_count = 0

    for issue in issues:
        desc = issue.get("description") or ""
        image_urls.update(extract_image_urls(desc))

        notes = get_issue_notes(pid, issue["iid"])
        notes_count += len(notes)
        for note in notes:
            body = note.get("body") or ""
            image_urls.update(extract_image_urls(body))

    return {
        "project_path": project["path_with_namespace"],
        "image_urls":   sorted(image_urls),
        "issues_count": len(issues),
        "notes_count":  notes_count,
    }


def generate_report(all_image_data):
    """生成 Markdown 格式的图片清理报告（删除前内容快照）"""
    total_projects = len(all_image_data)
    total_images   = sum(len(d["image_urls"])  for d in all_image_data)
    total_issues   = sum(d["issues_count"]     for d in all_image_data)
    total_notes    = sum(d["notes_count"]      for d in all_image_data)

    lines = [
        "# GitLab 图片文件清理报告（删除前快照）",
        "",
        f"生成时间: {datetime.now().strftime('%Y-%m-%d %H:%M:%S')}",
        f"根 Group ID: {GROUP_ID}",
        f"GitLab 地址: {GITLAB_URL}",
        "",
        "## 汇总统计",
        "",
        "| 指标 | 数量 |",
        "|------|------|",
        f"| 扫描项目数 | {total_projects} |",
        f"| 扫描 Issues 数 | {total_issues} |",
        f"| 扫描评论数 | {total_notes} |",
        f"| 发现图片链接数 | {total_images} |",
        "",
        "## 说明",
        "",
        "> 以下为从 Issue 描述及评论中提取的**图片访问 URL（删除前快照）**。",
        ">",
        "> **关于磁盘文件清理**：",
        "> GitLab v10+ 使用 Hashed Storage，Issue 附件以 `model_type='Project'` /",
        "> `uploader='FileUploader'` 存储于 `uploads` 表，与 Issue 记录不同表。",
        "> 通过 API 删除 Issue 时**不会级联删除** Upload 记录和磁盘文件。",
        "> 需在 GitLab 服务器上执行本次同步生成的 Rails 脚本来完成磁盘清理：",
        f"> `gitlab-rails runner /path/to/{RAILS_SCRIPT_FILE}`",
        "",
        "## 按项目分组的图片链接",
        "",
    ]

    has_images = False
    for data in all_image_data:
        if not data["image_urls"]:
            continue
        has_images = True
        lines += [
            f"### {data['project_path']}",
            "",
            f"- Issues 数: {data['issues_count']}",
            f"- 评论数: {data['notes_count']}",
            f"- 图片链接数: {len(data['image_urls'])}",
            "",
            "```",
        ]
        lines.extend(data["image_urls"])
        lines += ["```", ""]

    if not has_images:
        lines += ["*未发现任何图片上传链接*", ""]

    with open(REPORT_FILE, "w", encoding="utf-8") as f:
        f.write("\n".join(lines) + "\n")

    print(f"  报告已写入: {REPORT_FILE}")


# ==================== Labels ====================

def delete_project_labels(project):
    """
    删除项目所有 Labels。
    优先使用 project['_labels'] 缓存。
    返回 {deleted, failed}
    """
    pid   = project["id"]
    pname = project["path_with_namespace"]

    labels = project.get("_labels") or get_all_pages(f"/api/v4/projects/{pid}/labels")

    deleted = 0
    failed  = 0

    for label in labels:
        lid = label["id"]
        if api_delete(f"/api/v4/projects/{pid}/labels/{lid}"):
            deleted += 1
        else:
            failed += 1
            print(f"    [错误] 删除项目 Label '{label['name']}' 失败 (项目: {pname})")

    return {"deleted": deleted, "failed": failed}


def delete_group_labels(group):
    """
    删除 Group 所有 Labels。
    优先使用 group['_labels'] 缓存。
    返回 {deleted, failed}
    """
    gid   = group["id"]
    gname = group.get("full_path", str(gid))

    labels = group.get("_labels") or get_all_pages(f"/api/v4/groups/{gid}/labels")

    deleted = 0
    failed  = 0

    for label in labels:
        lid = label["id"]
        if api_delete(f"/api/v4/groups/{gid}/labels/{lid}"):
            deleted += 1
        else:
            failed += 1
            print(f"    [错误] 删除 Group Label '{label['name']}' 失败 (Group: {gname})")

    return {"deleted": deleted, "failed": failed}


# ==================== Rails 清理脚本生成 ====================

def generate_rails_script():
    """
    生成 Rails Runner 脚本，用于清理删除 Issues 后遗留在磁盘上的孤立上传文件。

    原理：
      Upload#destroy 触发 after_destroy 回调，由 CarrierWave 同步删除磁盘文件。
      直接 delete_all 只删数据库记录，不触发回调，文件将永久残留在磁盘。

    执行方式（在 GitLab 服务器上二选一）：
      1. gitlab-rails runner /path/to/{RAILS_SCRIPT_FILE}
      2. 将内容粘贴到 gitlab-rails console 中逐段执行
    """
    content = f"""\
#!/usr/bin/env ruby
# encoding: utf-8
# GitLab 孤立上传文件清理脚本
# 生成时间 : {datetime.now().strftime('%Y-%m-%d %H:%M:%S')}
# 根 Group ID : {GROUP_ID}
#
# 背景：
#   GitLab Issue 附件以 model_type='Project' / uploader='FileUploader'
#   存储于 uploads 表，与 Issue 记录不同表。通过 API 删除 Issue 时不会
#   级联删除 Upload 记录和磁盘文件，需执行本脚本进行清理。
#   Upload#destroy 触发 after_destroy 回调，由 CarrierWave 同步删除磁盘文件。
#
# 执行方式（在 GitLab 服务器上二选一）：
#   1. gitlab-rails runner /path/to/{RAILS_SCRIPT_FILE}
#   2. 粘贴到 gitlab-rails console 中逐段执行

NAMESPACE_ID = {GROUP_ID}

# ── 查询待清理记录 ────────────────────────────────────────────
uploads = Upload.where(
  model_type:   'Project',
  uploader:     'FileUploader',
  namespace_id: NAMESPACE_ID
)

puts "待清理 Upload 记录数: #{{uploads.count}}（namespace_id=#{{NAMESPACE_ID}}）"

if uploads.count == 0
  puts "无需清理，退出。"
  exit 0
end

# ── 执行清理（destroy 逐条触发 CarrierWave 文件删除回调）────────
puts "开始清理..."
deleted = 0
failed  = 0

uploads.each do |upload|
  begin
    upload.destroy!
    deleted += 1
  rescue => e
    failed += 1
    puts "  [错误] id=#{{upload.id}} path=#{{upload.path}}: #{{e.message}}"
  end
end

puts ""
puts "清理完成 — 成功删除: #{{deleted}}  失败: #{{failed}}"
"""

    with open(RAILS_SCRIPT_FILE, "w", encoding="utf-8") as f:
        f.write(content)

    print(f"  Rails 清理脚本已写入: {RAILS_SCRIPT_FILE}")
    print(f"  在 GitLab 服务器上执行：gitlab-rails runner /path/to/{RAILS_SCRIPT_FILE}")


# ==================== main() ====================

def main():
    print("=" * 60)
    print("GitLab 批量清理工具 - Issues & Labels")
    print("=" * 60)
    print(f"目标 GitLab : {GITLAB_URL}")
    print(f"根 Group ID : {GROUP_ID}")
    print()

    # ── Phase 1: 发现所有 Groups 和 Projects ──────────────────
    print("[Phase 1] 发现所有 Groups 和 Projects...")
    all_groups = get_all_groups(GROUP_ID)
    print(f"  发现 {len(all_groups)} 个 Group（含根组）")

    all_projects = get_all_projects(all_groups)
    print(f"  发现 {len(all_projects)} 个 Project")

    # ── Phase 2: 只读扫描图片 URL ─────────────────────────────
    print()
    print("[Phase 2] 扫描 Issues 和评论中的图片链接（只读）...")
    all_image_data = []

    for i, project in enumerate(all_projects, 1):
        pname = project["path_with_namespace"]
        print(f"  [{i}/{len(all_projects)}] {pname}")
        data = scan_project_images(project)
        all_image_data.append(data)
        if data["image_urls"]:
            print(f"    → 发现 {len(data['image_urls'])} 个图片链接")

    print()
    generate_report(all_image_data)

    # ── Phase 3: 统计汇总 ─────────────────────────────────────
    print()
    print("[Phase 3] 统计待删除内容...")

    total_issues = sum(len(p.get("_issues", [])) for p in all_projects)

    total_project_labels = 0
    for project in all_projects:
        labels = get_all_pages(f"/api/v4/projects/{project['id']}/labels")
        project["_labels"] = labels
        total_project_labels += len(labels)

    total_group_labels = 0
    for group in all_groups:
        labels = get_all_pages(f"/api/v4/groups/{group['id']}/labels")
        group["_labels"] = labels
        total_group_labels += len(labels)

    print(f"  待删除 Issues 总数        : {total_issues}")
    print(f"  待删除项目 Labels 总数    : {total_project_labels}")
    print(f"  待删除 Group Labels 总数  : {total_group_labels}")
    print()
    print(f"  图片扫描报告              : {REPORT_FILE}")

    # ── Phase 4: 双重确认 ─────────────────────────────────────
    print()
    print("[Phase 4] 操作确认")
    print("  !! 警告: 删除操作不可逆，将永久清除以上所有数据 !!")
    print()

    confirm1 = input("  第一次确认 — 输入 'yes' 继续: ").strip()
    if confirm1 != "yes":
        print("  已取消操作。")
        return

    confirm2 = input(f"  第二次确认 — 再次输入 Group ID ({GROUP_ID}) 确认: ").strip()
    if confirm2 != str(GROUP_ID):
        print("  Group ID 不匹配，已取消操作。")
        return

    print()
    print("  确认通过，开始执行删除操作...")

    stats = {
        "issues_deleted":         0,
        "issues_failed":          0,
        "project_labels_deleted": 0,
        "project_labels_failed":  0,
        "group_labels_deleted":   0,
        "group_labels_failed":    0,
    }

    # ── Phase 5: 删除 Issues ──────────────────────────────────
    print()
    print(f"[Phase 5] 删除 Issues（共 {len(all_projects)} 个项目）...")

    for i, project in enumerate(all_projects, 1):
        pname    = project["path_with_namespace"]
        n_issues = len(project.get("_issues", []))
        print(f"  [{i}/{len(all_projects)}] {pname}（{n_issues} 个 Issues）")

        result = delete_all_issues(project)
        stats["issues_deleted"] += result["deleted"]
        stats["issues_failed"]  += result["failed"]

        if result["deleted"] or result["failed"]:
            print(f"    删除: {result['deleted']}  失败: {result['failed']}")

    # ── Phase 6: 删除项目 Labels ──────────────────────────────
    print()
    print(f"[Phase 6] 删除项目 Labels（共 {len(all_projects)} 个项目）...")

    for i, project in enumerate(all_projects, 1):
        pname    = project["path_with_namespace"]
        n_labels = len(project.get("_labels", []))
        print(f"  [{i}/{len(all_projects)}] {pname}（{n_labels} 个 Labels）")

        result = delete_project_labels(project)
        stats["project_labels_deleted"] += result["deleted"]
        stats["project_labels_failed"]  += result["failed"]

    # ── Phase 7: 删除 Group Labels ────────────────────────────
    print()
    print(f"[Phase 7] 删除 Group Labels（共 {len(all_groups)} 个 Groups）...")

    for i, group in enumerate(all_groups, 1):
        gname    = group.get("full_path", str(group["id"]))
        n_labels = len(group.get("_labels", []))
        print(f"  [{i}/{len(all_groups)}] {gname}（{n_labels} 个 Labels）")

        result = delete_group_labels(group)
        stats["group_labels_deleted"] += result["deleted"]
        stats["group_labels_failed"]  += result["failed"]

    # ── Phase 8: 生成 Rails 孤立文件清理脚本 ──────────────────
    print()
    print("[Phase 8] 生成孤立上传文件清理脚本...")
    generate_rails_script()

    # ── Phase 9: 最终汇总 ─────────────────────────────────────
    print()
    print("=" * 60)
    print("[Phase 9] 最终汇总")
    print("=" * 60)
    print(f"  Issues       — 成功: {stats['issues_deleted']}  失败: {stats['issues_failed']}")
    print(f"  项目 Labels  — 成功: {stats['project_labels_deleted']}  失败: {stats['project_labels_failed']}")
    print(f"  Group Labels — 成功: {stats['group_labels_deleted']}  失败: {stats['group_labels_failed']}")
    print()
    print(f"  图片清理报告   : {REPORT_FILE}")
    print(f"  Rails 清理脚本 : {RAILS_SCRIPT_FILE}")
    print()
    print("  !! 后续操作：将 Rails 脚本上传至 GitLab 服务器并执行：")
    print(f"     gitlab-rails runner /path/to/{RAILS_SCRIPT_FILE}")
    print("=" * 60)


if __name__ == "__main__":
    main()
