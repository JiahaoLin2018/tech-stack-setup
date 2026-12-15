#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
Nexus Maven 仓库迁移脚本 - 增强版
从 Nexus A 的 maven-release 迁移到 Nexus B 的 maven-st-release

功能特性:
1. 修复主文件上传 404 错误
2. 添加调试日志
3. 优化 Maven 坐标解析
4. 添加目标仓库验证
5. 支持选择特定文件夹复制
6. 支持全量复制

使用方法:
    # 交互式模式（推荐）
    python nexus_copy.py --interactive
    
    # 全量复制所有文件
    python nexus_copy.py --phase all --full-copy
    
    # 只复制特定文件夹
    python nexus_copy.py --phase all --paths com/grand org/springframework
    
    # 只迁移主文件（全量）
    python nexus_copy.py --phase main --full-copy
    
    # 只迁移主文件（指定路径）
    python nexus_copy.py --phase main --paths com/grand
    
    # 启用调试模式
    python nexus_copy.py --interactive --debug
"""

import requests
from requests.auth import HTTPBasicAuth
import os
import json
import argparse
import logging
from urllib.parse import urljoin, quote
from datetime import datetime
from typing import Dict, List, Optional
import time

# ==================== 默认配置 ====================
DEFAULT_CONFIG = {
    "nexus_a": {
        "url": "http://CHANGE_ME_SRC_NEXUS_HOST",
        "repository": "maven-releases",
        "username": "admin",
        "password": "CHANGE_ME_SRC_NEXUS_PASSWORD"
    },
    "nexus_b": {
        "url": "http://CHANGE_ME_DST_NEXUS_HOST:8081",
        "repository": "maven-ukon-releases",
        "username": "admin",
        "password": "CHANGE_ME_DST_NEXUS_PASSWORD"
    },
    "temp_dir": "./nexus_temp",
    "verify_ssl": False,
    "retry_times": 3,
    "sleep_interval": 0.5,
    "debug": True  # 添加调试模式
}

# ===============================================

class MigrationLogger:
    """迁移日志管理器"""
    
    def __init__(self, log_dir: str = "./logs"):
        os.makedirs(log_dir, exist_ok=True)
        timestamp = datetime.now().strftime("%Y%m%d_%H%M%S")
        log_file = os.path.join(log_dir, f"migration_{timestamp}.log")
        
        # 配置日志
        logging.basicConfig(
            level=logging.INFO,
            format='%(asctime)s - %(levelname)s - %(message)s',
            handlers=[
                logging.FileHandler(log_file, encoding='utf-8'),
                logging.StreamHandler()
            ]
        )
        self.logger = logging.getLogger(__name__)
        
        # 进度记录文件
        self.progress_file = os.path.join(log_dir, "migration_progress.json")
        self.progress = self._load_progress()
    
    def _load_progress(self) -> Dict:
        """加载迁移进度"""
        if os.path.exists(self.progress_file):
            try:
                with open(self.progress_file, 'r', encoding='utf-8') as f:
                    return json.load(f)
            except:
                pass
        return {
            "completed_main": [],
            "completed_secondary": [],
            "failed": []
        }
    
    def save_progress(self):
        """保存迁移进度"""
        with open(self.progress_file, 'w', encoding='utf-8') as f:
            json.dump(self.progress, indent=2, fp=f)
    
    def is_completed(self, path: str, file_type: str) -> bool:
        """检查文件是否已迁移"""
        if file_type == "main":
            return path in self.progress["completed_main"]
        else:
            return path in self.progress["completed_secondary"]
    
    def mark_completed(self, path: str, file_type: str):
        """标记文件已完成"""
        if file_type == "main":
            if path not in self.progress["completed_main"]:
                self.progress["completed_main"].append(path)
        else:
            if path not in self.progress["completed_secondary"]:
                self.progress["completed_secondary"].append(path)
        self.save_progress()
    
    def mark_failed(self, path: str, error: str):
        """标记失败的文件"""
        self.progress["failed"].append({"path": path, "error": error})
        self.save_progress()


class NexusMigrator:
    """Nexus 仓库迁移器"""
    
    def __init__(self, config: Dict, logger: MigrationLogger, path_filters: List[str] = None):
        self.config = config
        self.logger = logger.logger
        self.progress_tracker = logger
        self.debug = config.get("debug", False)
        self.path_filters = path_filters or []  # 路径过滤器列表
        
        # 禁用 SSL 警告
        if not config.get("verify_ssl", False):
            import urllib3
            urllib3.disable_warnings(urllib3.exceptions.InsecureRequestWarning)
        
        # 配置源和目标会话
        self.session_a = self._create_session(config["nexus_a"])
        self.session_b = self._create_session(config["nexus_b"])
        
        # 创建临时目录
        self.temp_dir = config.get("temp_dir", "./nexus_temp")
        os.makedirs(self.temp_dir, exist_ok=True)
        
        # 文件类型定义
        self.main_extensions = ['.jar', '.pom', '.war', '.ear', '.aar', '.zip', '.tar.gz', '.tgz', '.tar']
        self.checksum_extensions = ['.md5', '.sha1', '.sha256', '.sha512']
        
        # 验证目标仓库
        self._verify_target_repository()
        
    def _create_session(self, nexus_config: Dict) -> requests.Session:
        """创建 Nexus 会话"""
        session = requests.Session()
        session.auth = HTTPBasicAuth(
            nexus_config["username"],
            nexus_config["password"]
        )
        session.verify = self.config.get("verify_ssl", False)
        return session
    
    def _verify_target_repository(self):
        """验证目标仓库是否存在且可访问"""
        nexus_b = self.config["nexus_b"]
        self.logger.info(f"验证目标仓库: {nexus_b['url']}/repository/{nexus_b['repository']}")
        
        try:
            # 检查仓库是否存在
            url = f"{nexus_b['url']}/service/rest/v1/repositories"
            response = self.session_b.get(url, timeout=10)
            response.raise_for_status()
            
            repositories = response.json()
            repo_names = [repo['name'] for repo in repositories]
            
            if nexus_b['repository'] not in repo_names:
                self.logger.error(f"❌ 目标仓库 '{nexus_b['repository']}' 不存在!")
                self.logger.error(f"可用仓库: {', '.join(repo_names)}")
                raise Exception(f"仓库不存在: {nexus_b['repository']}")
            
            # 检查仓库类型
            target_repo = next(r for r in repositories if r['name'] == nexus_b['repository'])
            repo_format = target_repo.get('format')
            repo_type = target_repo.get('type')
            
            self.logger.info(f"✓ 目标仓库验证成功:")
            self.logger.info(f"  - 名称: {nexus_b['repository']}")
            self.logger.info(f"  - 格式: {repo_format}")
            self.logger.info(f"  - 类型: {repo_type}")
            
            if repo_format != 'maven2':
                self.logger.warning(f"⚠️  仓库格式为 {repo_format}, 不是 maven2, 可能无法正常上传!")
            
            if repo_type != 'hosted':
                self.logger.warning(f"⚠️  仓库类型为 {repo_type}, 不是 hosted, 可能无法上传!")
                
        except Exception as e:
            self.logger.error(f"❌ 目标仓库验证失败: {e}")
            raise
    
    def get_all_assets(self) -> Dict[str, List]:
        """获取并分类所有资源"""
        nexus_a = self.config["nexus_a"]
        self.logger.info(f"正在获取 {nexus_a['url']} 仓库 {nexus_a['repository']} 的资源列表...")
        
        # 如果有路径过滤器，显示过滤信息
        if self.path_filters:
            self.logger.info(f"启用路径过滤，只复制以下路径:")
            for path_filter in self.path_filters:
                self.logger.info(f"  - {path_filter}")
        else:
            self.logger.info(f"全量复制模式 - 将复制所有文件")
        
        all_assets = []
        continuation_token = None
        
        while True:
            url = f"{nexus_a['url']}/service/rest/v1/assets"
            params = {"repository": nexus_a["repository"]}
            
            if continuation_token:
                params["continuationToken"] = continuation_token
            
            try:
                response = self.session_a.get(url, params=params, timeout=30)
                response.raise_for_status()
                data = response.json()
                
                items = data.get("items", [])
                all_assets.extend(items)
                self.logger.info(f"已获取 {len(all_assets)} 个资源...")
                
                continuation_token = data.get("continuationToken")
                if not continuation_token:
                    break
                    
            except Exception as e:
                self.logger.error(f"获取资源列表失败: {e}")
                break
        
        self.logger.info(f"共找到 {len(all_assets)} 个资源")
        
        # 应用路径过滤
        if self.path_filters:
            filtered_assets = self._filter_assets_by_path(all_assets)
            self.logger.info(f"过滤后剩余 {len(filtered_assets)} 个资源")
            all_assets = filtered_assets
        
        # 分类资源
        categorized = self._categorize_assets(all_assets)
        
        self.logger.info(f"分类结果:")
        self.logger.info(f"  主文件: {len(categorized['main'])} 个")
        self.logger.info(f"  校验文件: {len(categorized['checksum'])} 个")
        self.logger.info(f"  其他文件: {len(categorized['other'])} 个")
        
        return categorized
    
    def _filter_assets_by_path(self, assets: List) -> List:
        """根据路径过滤器过滤资源"""
        filtered = []
        for asset in assets:
            path = asset.get("path", "")
            # 检查路径是否匹配任一过滤器
            for path_filter in self.path_filters:
                # 规范化路径（去掉前导斜杠）
                normalized_path = path.lstrip('/')
                normalized_filter = path_filter.lstrip('/')
                
                # 检查是否匹配（支持前缀匹配）
                if normalized_path.startswith(normalized_filter):
                    filtered.append(asset)
                    break
        return filtered
    
    def _categorize_assets(self, assets: List) -> Dict[str, List]:
        """分类资源"""
        main_files = []
        checksum_files = []
        other_files = []
        
        for asset in assets:
            path = asset.get("path", "")
            filename = os.path.basename(path)
            
            # 检查主文件
            if any(filename.endswith(ext) for ext in self.main_extensions):
                main_files.append(asset)
            # 检查校验文件
            elif any(filename.endswith(ext) for ext in self.checksum_extensions):
                checksum_files.append(asset)
            # 其他文件
            else:
                other_files.append(asset)
        
        return {
            'main': main_files,
            'checksum': checksum_files,
            'other': other_files
        }
    
    def download_asset(self, asset: Dict) -> Optional[str]:
        """下载资源"""
        download_url = asset.get("downloadUrl")
        path = asset.get("path")
        
        if not download_url or not path:
            return None
        
        local_path = os.path.join(self.temp_dir, path)
        os.makedirs(os.path.dirname(local_path), exist_ok=True)
        
        retry_times = self.config.get("retry_times", 3)
        
        for attempt in range(retry_times):
            try:
                if self.debug:
                    self.logger.debug(f"下载 URL: {download_url}")
                self.logger.info(f"下载 ({attempt + 1}/{retry_times}): {path}")
                response = self.session_a.get(download_url, stream=True, timeout=60)
                response.raise_for_status()
                
                with open(local_path, 'wb') as f:
                    for chunk in response.iter_content(chunk_size=8192):
                        f.write(chunk)
                
                file_size = os.path.getsize(local_path)
                if self.debug:
                    self.logger.debug(f"下载成功, 文件大小: {file_size} bytes")
                
                return local_path
            except Exception as e:
                self.logger.warning(f"下载失败 (尝试 {attempt + 1}/{retry_times}): {e}")
                if attempt == retry_times - 1:
                    self.logger.error(f"下载彻底失败: {path}")
                    return None
                time.sleep(2 ** attempt)  # 指数退避
        
        return None
    
    def upload_asset(self, local_path: str, remote_path: str, asset_type: str = "main") -> bool:
        """统一的上传方法"""
        if asset_type == "main":
            return self._upload_main_file(local_path, remote_path)
        else:
            return self._upload_raw_file(local_path, remote_path)
    
    def _upload_main_file(self, local_path: str, remote_path: str) -> bool:
        """上传主文件 - 修复版"""
        nexus_b = self.config["nexus_b"]
        
        # 解析路径
        # 路径格式: /com/grand/cabin-consul/1.0.0.RELEASE/cabin-consul-1.0.0.RELEASE.jar
        path_parts = remote_path.strip('/').split('/')
        
        if len(path_parts) < 3:
            self.logger.warning(f"跳过无效路径 (路径太短): {remote_path}")
            return False
        
        filename = path_parts[-1]
        version = path_parts[-2]
        artifact_id = path_parts[-3]
        group_parts = path_parts[:-3]
        group_id = '.'.join(group_parts)
        
        if self.debug:
            self.logger.debug(f"路径解析:")
            self.logger.debug(f"  原始路径: {remote_path}")
            self.logger.debug(f"  groupId: {group_id}")
            self.logger.debug(f"  artifactId: {artifact_id}")
            self.logger.debug(f"  version: {version}")
            self.logger.debug(f"  filename: {filename}")
        
        # 提取扩展名
        extension = None
        classifier = None
        
        # 处理复合扩展名 (如 .tar.gz)
        if filename.endswith('.tar.gz'):
            extension = 'tar.gz'
            base_name = filename[:-7]
        else:
            parts = filename.rsplit('.', 1)
            if len(parts) == 2:
                extension = parts[1]
                base_name = parts[0]
            else:
                self.logger.warning(f"无法解析扩展名: {filename}")
                return False
        
        # 提取 classifier (如果有)
        # 例: artifact-1.0.0-sources.jar -> classifier = sources
        expected_prefix = f"{artifact_id}-{version}"
        if base_name.startswith(expected_prefix):
            suffix = base_name[len(expected_prefix):]
            if suffix and suffix.startswith('-'):
                classifier = suffix[1:]  # 去掉前导的 '-'
        
        if self.debug:
            self.logger.debug(f"  extension: {extension}")
            self.logger.debug(f"  classifier: {classifier}")
        
        # 方法1: 使用 Components API (推荐)
        upload_url = f"{nexus_b['url']}/service/rest/v1/components"
        params = {'repository': nexus_b['repository']}
        
        try:
            with open(local_path, 'rb') as f:
                files = {
                    'maven2.asset1': (filename, f, 'application/octet-stream')
                }
                
                data = {
                    'maven2.groupId': group_id,
                    'maven2.artifactId': artifact_id,
                    'maven2.version': version,
                    'maven2.asset1.extension': extension
                }
                
                if classifier:
                    data['maven2.asset1.classifier'] = classifier
                
                if self.debug:
                    self.logger.debug(f"上传数据: {data}")
                    self.logger.debug(f"上传 URL: {upload_url}")
                
                self.logger.info(f"上传主文件: {remote_path}")
                response = self.session_b.post(
                    upload_url, 
                    params=params, 
                    data=data, 
                    files=files, 
                    timeout=120
                )
                
                if self.debug:
                    self.logger.debug(f"响应状态码: {response.status_code}")
                    self.logger.debug(f"响应内容: {response.text[:500]}")
                
                if response.status_code in [200, 201, 204]:
                    self.logger.info(f"✓ 上传成功: {remote_path}")
                    return True
                else:
                    self.logger.error(f"✗ 上传失败 ({response.status_code}): {remote_path}")
                    self.logger.error(f"响应: {response.text[:500]}")
                    
                    # 如果 Components API 失败,尝试直接上传
                    self.logger.info("尝试使用直接上传方式...")
                    return self._upload_raw_file(local_path, remote_path)
                    
        except Exception as e:
            self.logger.error(f"✗ 上传异常: {remote_path} - {e}")
            
            # 异常时也尝试直接上传
            self.logger.info("尝试使用直接上传方式...")
            return self._upload_raw_file(local_path, remote_path)
    
    def _upload_raw_file(self, local_path: str, remote_path: str) -> bool:
        """上传原始文件 (直接 PUT 方式)"""
        nexus_b = self.config["nexus_b"]
        
        # 确保路径以 / 开头
        if not remote_path.startswith('/'):
            remote_path = '/' + remote_path
        
        upload_url = f"{nexus_b['url']}/repository/{nexus_b['repository']}{remote_path}"
        
        if self.debug:
            self.logger.debug(f"直接上传 URL: {upload_url}")
        
        try:
            with open(local_path, 'rb') as f:
                file_size = os.path.getsize(local_path)
                self.logger.info(f"直接上传: {remote_path} ({file_size} bytes)")
                
                response = self.session_b.put(
                    upload_url, 
                    data=f, 
                    timeout=60,
                    headers={'Content-Type': 'application/octet-stream'}
                )
            
            if self.debug:
                self.logger.debug(f"响应状态码: {response.status_code}")
                if response.status_code not in [200, 201, 204]:
                    self.logger.debug(f"响应内容: {response.text[:500]}")
            
            if response.status_code in [200, 201, 204]:
                self.logger.info(f"✓ 上传成功: {remote_path}")
                return True
            elif response.status_code == 404:
                self.logger.warning(f"⊙ 跳过(404,可能需要先上传主文件): {remote_path}")
                return True  # 对于校验文件,404不算失败
            else:
                self.logger.error(f"✗ 上传失败 ({response.status_code}): {remote_path}")
                self.logger.error(f"响应: {response.text[:500]}")
                return False
                
        except Exception as e:
            self.logger.error(f"✗ 上传异常: {remote_path} - {e}")
            return False
    
    def migrate_files(self, assets: List, file_type: str) -> Dict[str, int]:
        """迁移文件列表"""
        total = len(assets)
        success = 0
        failed = 0
        skipped = 0
        
        self.logger.info(f"\n{'='*60}")
        self.logger.info(f"开始迁移 {file_type} 文件，共 {total} 个")
        self.logger.info(f"{'='*60}\n")
        
        for idx, asset in enumerate(assets, 1):
            path = asset.get("path")
            
            # 检查是否已完成
            if self.progress_tracker.is_completed(path, file_type):
                skipped += 1
                self.logger.info(f"[{idx}/{total}] ⊙ 跳过已完成: {path}")
                continue
            
            self.logger.info(f"\n[{idx}/{total}] 处理: {path}")
            
            # 下载
            local_path = self.download_asset(asset)
            if not local_path:
                failed += 1
                self.progress_tracker.mark_failed(path, "下载失败")
                continue
            
            # 上传
            upload_success = self.upload_asset(local_path, path, file_type)
            
            # 清理临时文件
            try:
                os.remove(local_path)
            except Exception as e:
                self.logger.warning(f"清理临时文件失败: {e}")
            
            if upload_success:
                success += 1
                self.progress_tracker.mark_completed(path, file_type)
            else:
                failed += 1
                self.progress_tracker.mark_failed(path, "上传失败")
            
            # 休眠避免过载
            time.sleep(self.config.get("sleep_interval", 0.5))
        
        return {
            "total": total,
            "success": success,
            "failed": failed,
            "skipped": skipped
        }
    
    def migrate(self, phase: str = "all"):
        """执行迁移
        
        Args:
            phase: 迁移阶段 - "all", "main", "secondary"
        """
        start_time = datetime.now()
        self.logger.info(f"\n{'='*60}")
        self.logger.info(f"开始迁移 - 模式: {phase}")
        self.logger.info(f"{'='*60}\n")
        
        # 获取所有资源
        assets_by_type = self.get_all_assets()
        
        results = {}
        
        if phase in ["all", "main"]:
            # 迁移主文件
            results["main"] = self.migrate_files(assets_by_type['main'], "main")
        
        if phase in ["all", "secondary"]:
            # 迁移校验文件
            results["checksum"] = self.migrate_files(assets_by_type['checksum'], "secondary")
            # 迁移其他文件
            results["other"] = self.migrate_files(assets_by_type['other'], "secondary")
        
        # 输出总结
        end_time = datetime.now()
        duration = end_time - start_time
        
        self.logger.info(f"\n{'='*60}")
        self.logger.info("迁移完成总结")
        self.logger.info(f"{'='*60}")
        self.logger.info(f"总耗时: {duration}")
        
        for file_type, stats in results.items():
            self.logger.info(f"\n{file_type} 文件:")
            self.logger.info(f"  总数: {stats['total']}")
            self.logger.info(f"  成功: {stats['success']}")
            self.logger.info(f"  失败: {stats['failed']}")
            self.logger.info(f"  跳过: {stats['skipped']}")
        
        self.logger.info(f"\n{'='*60}\n")


def load_config(config_file: Optional[str] = None) -> Dict:
    """加载配置"""
    if config_file and os.path.exists(config_file):
        with open(config_file, 'r', encoding='utf-8') as f:
            return json.load(f)
    return DEFAULT_CONFIG


def interactive_mode() -> tuple:
    """交互式选择迁移模式
    
    Returns:
        tuple: (phase, path_filters) - 迁移阶段和路径过滤器列表
    """
    print("\n" + "="*60)
    print("Nexus Maven 仓库迁移工具 - 修复版")
    print("="*60)
    print("\n请选择迁移模式:")
    print("  1. 完整迁移 (一次性迁移所有文件)")
    print("  2. 只迁移主文件 (jar, pom, war 等)")
    print("  3. 只迁移次要文件 (校验文件和 metadata)")
    print("  4. 退出")
    
    phase = None
    while not phase:
        choice = input("\n请输入选项 (1-4): ").strip()
        if choice == "1":
            phase = "all"
        elif choice == "2":
            phase = "main"
        elif choice == "3":
            phase = "secondary"
        elif choice == "4":
            print("退出程序")
            exit(0)
        else:
            print("无效选项,请重新输入")
    
    # 询问是否需要过滤特定文件夹
    print("\n" + "="*60)
    print("选择复制范围:")
    print("="*60)
    print("  1. 全量复制 (复制所有文件)")
    print("  2. 选择特定文件夹复制")
    
    path_filters = []
    while True:
        choice = input("\n请输入选项 (1-2): ").strip()
        if choice == "1":
            # 全量复制，不设置过滤器
            print("✓ 将进行全量复制")
            break
        elif choice == "2":
            # 选择特定文件夹
            print("\n请输入要复制的文件夹路径（可输入多个，每行一个）")
            print("路径格式示例:")
            print("  - com/grand/cabin-consul (复制 com.grand.cabin-consul 包)")
            print("  - com/grand (复制 com.grand 下的所有包)")
            print("  - org/springframework (复制 org.springframework 下的所有包)")
            print("\n输入完成后，输入空行结束:")
            
            while True:
                path = input("路径: ").strip()
                if not path:
                    if path_filters:
                        break
                    else:
                        print("至少需要输入一个路径!")
                        continue
                path_filters.append(path)
                print(f"  ✓ 已添加: {path}")
            
            print(f"\n将复制以下 {len(path_filters)} 个路径:")
            for pf in path_filters:
                print(f"  - {pf}")
            break
        else:
            print("无效选项,请重新输入")
    
    return phase, path_filters


def main():
    """主函数"""
    parser = argparse.ArgumentParser(description="Nexus Maven 仓库迁移工具 - 修复版")
    parser.add_argument(
        "--phase",
        choices=["all", "main", "secondary"],
        help="迁移阶段: all(全部), main(主文件), secondary(次要文件)"
    )
    parser.add_argument(
        "--config",
        help="配置文件路径 (JSON 格式)"
    )
    parser.add_argument(
        "--interactive",
        action="store_true",
        help="交互式模式"
    )
    parser.add_argument(
        "--reset-progress",
        action="store_true",
        help="重置迁移进度"
    )
    parser.add_argument(
        "--debug",
        action="store_true",
        help="启用调试模式"
    )
    parser.add_argument(
        "--paths",
        nargs="+",
        help="指定要复制的文件夹路径，支持多个路径，例如: --paths com/grand org/springframework"
    )
    parser.add_argument(
        "--full-copy",
        action="store_true",
        help="全量复制所有文件（默认模式）"
    )
    
    args = parser.parse_args()
    
    # 加载配置
    config = load_config(args.config)
    
    # 设置调试模式
    if args.debug:
        config["debug"] = True
    
    # 初始化日志
    migration_logger = MigrationLogger()
    
    # 重置进度
    if args.reset_progress:
        migration_logger.progress = {
            "completed_main": [],
            "completed_secondary": [],
            "failed": []
        }
        migration_logger.save_progress()
        print("已重置迁移进度")
        return
    
    # 确定迁移模式和路径过滤器
    path_filters = []
    if args.interactive:
        phase, path_filters = interactive_mode()
    elif args.phase:
        phase = args.phase
        # 如果指定了路径过滤器
        if args.paths and not args.full_copy:
            path_filters = args.paths
            print(f"\n将复制以下 {len(path_filters)} 个路径:")
            for pf in path_filters:
                print(f"  - {pf}")
    else:
        # 默认交互模式
        phase, path_filters = interactive_mode()
    
    # 执行迁移
    try:
        migrator = NexusMigrator(config, migration_logger, path_filters)
        migrator.migrate(phase)
    except Exception as e:
        migration_logger.logger.error(f"迁移过程发生错误: {e}")
        raise


if __name__ == "__main__":
    main()