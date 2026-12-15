#!/usr/bin/env python3
# migrate_projects.py

import requests
import subprocess
import os
import sys
import shutil
import time
import stat

# 配置
# v17.4.1-ee -> v17.7.7-ee 
SOURCE_URL = "http://CHANGE_ME_SRC_GITLAB_HOST"
TARGET_URL = "http://CHANGE_ME_DST_GITLAB_HOST"
SOURCE_TOKEN = "CHANGE_ME_SRC_GITLAB_TOKEN"
TARGET_TOKEN = "CHANGE_ME_DST_GITLAB_TOKEN"
SOURCE_GROUP_ID = 4  # 源Group ID
TARGET_GROUP_ID = 104  # 目标Group ID

def get_projects(gitlab_url, token, group_id):
    """获取Group下的所有项目"""
    headers = {"PRIVATE-TOKEN": token}
    projects = []
    page = 1
    
    while True:
        response = requests.get(
            f"{gitlab_url}/api/v4/groups/{group_id}/projects",
            headers=headers,
            params={"per_page": 100, "page": page}
        )
        
        if response.status_code != 200:
            print(f"错误: {response.status_code}")
            break
            
        data = response.json()
        if not data:
            break
            
        projects.extend(data)
        page += 1
    
    return projects

def remove_readonly(func, path, excinfo):
    """处理只读文件删除问题（Windows）"""
    os.chmod(path, stat.S_IWRITE)
    func(path)

def cleanup_temp_dir(temp_dir, max_retries=3):
    """清理临时目录，处理 Windows 文件锁定问题"""
    if not os.path.exists(temp_dir):
        return
    
    for i in range(max_retries):
        try:
            shutil.rmtree(temp_dir, onerror=remove_readonly)
            return
        except Exception as e:
            if i < max_retries - 1:
                print(f"  等待文件释放... ({i+1}/{max_retries})")
                time.sleep(1)
            else:
                print(f"  警告: 清理临时目录失败 - {e}")
                print(f"  请手动删除目录: {temp_dir}")

def create_project(gitlab_url, token, group_id, project_name, project_path):
    """在目标GitLab创建项目，如果已存在则返回已有项目"""
    headers = {"PRIVATE-TOKEN": token}
    
    # 先检查项目是否已存在
    search_response = requests.get(
        f"{gitlab_url}/api/v4/groups/{group_id}/projects",
        headers=headers,
        params={"search": project_path}
    )
    
    if search_response.status_code == 200:
        existing_projects = search_response.json()
        for proj in existing_projects:
            if proj['path'] == project_path:
                print(f"  项目已存在，将使用现有项目")
                return proj
    
    # 创建新项目
    data = {
        "name": project_name,
        "path": project_path,
        "namespace_id": group_id
    }
    
    response = requests.post(
        f"{gitlab_url}/api/v4/projects",
        headers=headers,
        json=data
    )
    
    if response.status_code == 201:
        return response.json()
    else:
        error_msg = response.json()
        print(f"  创建项目失败: {error_msg}")
        return None

def migrate_repository(source_url, target_url, project_path):
    """迁移Git仓库"""
    temp_dir = f"temp_{project_path}"
    
    try:
        # 克隆源仓库
        print(f"  克隆 {project_path}...")
        result = subprocess.run([
            "git", "clone", "--mirror", source_url, temp_dir
        ], capture_output=True, text=True)
        
        if result.returncode != 0:
            print(f"  克隆失败！")
            print(f"  错误信息: {result.stderr}")
            return False
        
        # 推送所有分支
        print(f"  推送分支...")
        result = subprocess.run([
            "git", "-C", temp_dir, "push", "--all", target_url
        ], capture_output=True, text=True)
        
        if result.returncode != 0:
            print(f"  推送分支失败！")
            print(f"  错误信息: {result.stderr}")
            return False
        
        # 推送所有标签
        print(f"  推送标签...")
        result = subprocess.run([
            "git", "-C", temp_dir, "push", "--tags", target_url
        ], capture_output=True, text=True)
        
        if result.returncode != 0:
            print(f"  推送标签失败！")
            print(f"  错误信息: {result.stderr}")
            return False
        
        print(f"  ✓ 推送完成（已忽略 GitLab 内部引用）")
        return True
    except Exception as e:
        print(f"  异常: {e}")
        return False
    finally:
        # 清理临时目录（无论成功或失败都执行）
        cleanup_temp_dir(temp_dir)

def main():
    print("=" * 50)
    print("GitLab 批量项目迁移工具")
    print("=" * 50)
    
    # 获取源项目列表
    print("\n1. 获取源项目列表...")
    source_projects = get_projects(SOURCE_URL, SOURCE_TOKEN, SOURCE_GROUP_ID)
    print(f"   找到 {len(source_projects)} 个项目")
    
    # 显示项目列表
    print("\n2. 项目列表:")
    for i, project in enumerate(source_projects, 1):
        print(f"   {i}. {project['name']} ({project['path']})")
    
    # 确认
    confirm = input("\n是否继续迁移？(yes/no): ")
    if confirm.lower() != 'yes':
        print("取消迁移")
        return
    
    # 开始迁移
    print("\n3. 开始迁移...")
    success_count = 0
    fail_count = 0
    
    for project in source_projects:
        print(f"\n处理项目: {project['name']}")
        
        # 在目标GitLab创建项目
        target_project = create_project(
            TARGET_URL, 
            TARGET_TOKEN, 
            TARGET_GROUP_ID,
            project['name'],
            project['path']
        )
        
        if not target_project:
            print(f"  ✗ 创建项目失败，跳过 {project['name']}")
            fail_count += 1
            continue
        
        print(f"  ✓ 项目已创建")
        
        # 迁移仓库
        # 处理 http 和 https 两种协议
        source_repo_url = project['http_url_to_repo']
        if source_repo_url.startswith('https://'):
            source_repo_url = source_repo_url.replace('https://', f'https://oauth2:{SOURCE_TOKEN}@')
        elif source_repo_url.startswith('http://'):
            source_repo_url = source_repo_url.replace('http://', f'http://oauth2:{SOURCE_TOKEN}@')
        
        target_repo_url = target_project['http_url_to_repo']
        if target_repo_url.startswith('https://'):
            target_repo_url = target_repo_url.replace('https://', f'https://oauth2:{TARGET_TOKEN}@')
        elif target_repo_url.startswith('http://'):
            target_repo_url = target_repo_url.replace('http://', f'http://oauth2:{TARGET_TOKEN}@')
        
        print(f"  源地址: {project['http_url_to_repo']}")
        print(f"  目标地址: {target_project['http_url_to_repo']}")
        
        if migrate_repository(source_repo_url, target_repo_url, project['path']):
            print(f"  ✓ {project['name']} 迁移成功")
            success_count += 1
        else:
            print(f"  ✗ {project['name']} 迁移失败")
            fail_count += 1
    
    # 总结
    print("\n" + "=" * 50)
    print(f"迁移完成！")
    print(f"成功: {success_count} 个")
    print(f"失败: {fail_count} 个")
    print("=" * 50)

if __name__ == "__main__":
    main()