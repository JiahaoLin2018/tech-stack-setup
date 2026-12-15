#!/bin/bash

# ============================================================
# 内部固定配置 - 环境无关（所有环境共用）
# ============================================================

# K8s 重启策略
k8sRestartPolicy='Always'

# 前端应用固定端口（nginx）
appPort=80

# 环境列表（用于镜像重用检索）
envList='dev fws fat uat prod'

# Node.js 安装路径前缀
nodeHomePrefix='/opt/node'

# Yarn Classic 安装路径前缀
yarnHomePrefix='/opt/yarn'

# pnpm 独立安装路径前缀
pnpmHomePrefix='/opt/pnpm'

# Node.js 构建最大内存限制（MB）
nodeMaxOldSpaceSize=9216

# ============================================================
# 内部固定配置 - 环境相关（按环境区分，在 initExternalParams 之后调用）
# ============================================================

function initEnvConfig() {
  case "${currentEnv}" in
    "dev")
      echo "[ERROR] 此runner不可允许此环境: ${currentEnv}"
      exit 1
      ;;
    "fws")
      echo "[ERROR] 此runner不可允许此环境: ${currentEnv}"
      exit 1
      ;;
    "fat")
      echo "[ERROR] 此runner不可允许此环境: ${currentEnv}"
      exit 1
      ;;
    "uat")
      echo "[ERROR] 此runner不可允许此环境: ${currentEnv}"
      exit 1
      ;;
    "prod")
      # Harbor 镜像仓库
      harborHost='harbor.yc.com'
      harborUsername='admin'
      harborPassword='CHANGE_ME_HARBOR_PASSWORD'
      # Apollo 配置中心
      apolloHost='apollo-configservice.yc.com:8080'
      # K8s
      k8sConfig='/home/gitlab-runner/.kube/prod-config'
      ;;
    *)
      echo "[ERROR] 不支持的环境: ${currentEnv}"
      exit 1
      ;;
  esac

  # 派生值（依赖环境配置，统一在此计算）
  baseHtmlImage="${harborHost}/ext-wh/docker.io/nginx:1.21.6"
  appImage="${harborHost}/projects/${currentEnv}/${appId}:${imageTag}"
}

# ============================================================
# 外部传入配置（CI/CD 环境变量统一在此解析）
# ============================================================
# 使用到的 CI 变量：
#   NODEJS_V            - Node.js 版本号
#   NODEJS_YARN_V       - Yarn 版本号（与 NODEJS_PNPM_V 二选一）
#   NODEJS_PNPM_V       - pnpm 版本号（与 NODEJS_YARN_V 二选一）
#   APP_ID              - 应用ID（可选，默认取 CI_PROJECT_NAME）
#   CI_ENVIRONMENT_NAME - 部署目标环境
#   CI_COMMIT_SHA       - Git commit SHA（取前8位作为镜像tag）
#   CI_PROJECT_NAME     - GitLab 项目名称
#   CI_PROJECT_URL      - GitLab 项目URL
#   GITLAB_USER_EMAIL   - 提交者邮箱

function initExternalParams() {
  # node version
  nodejsVersion=${NODEJS_V}

  # 包管理器互斥校验（NODEJS_YARN_V 与 NODEJS_PNPM_V 只能设置其中一个）
  if [ -n "${NODEJS_YARN_V}" ] && [ -n "${NODEJS_PNPM_V}" ]; then
    echo "[ERROR] NODEJS_YARN_V 与 NODEJS_PNPM_V 不可同时设置，请只保留其中一个"
    exit 1
  elif [ -n "${NODEJS_PNPM_V}" ]; then
    packageManager='pnpm'
    pnpmVersion=${NODEJS_PNPM_V}
  else
    packageManager='yarn'
    yarnVersion=${NODEJS_YARN_V:-v1.22.19}
  fi

  # appId
  if [ x${APP_ID} == x ]; then
    appId=${CI_PROJECT_NAME}
  else
    appId=${APP_ID}
  fi
  if [ -z "$(echo ${appId} | grep -E -o '^[a-z0-9]([-a-z0-9]*[a-z0-9])?$')" ]; then
    echo "[ERROR] 应用ID \"${appId}\" 不符合规范。它只能由小写字母、数字、短横线(-)组成，并以小写字母或数字开始和结尾。"
    exit 1
  fi

  # currentEnv
  if [ x${CI_ENVIRONMENT_NAME} == x ]; then
    echo "[ERROR] 未设置应用部署到哪个环境，CI_ENVIRONMENT_NAME 环境变量为空"
    exit 1
  elif [ "${CI_ENVIRONMENT_NAME}" == "dev" ]; then
    echo "[WARING] DEV不发布。"
    exit 1
  else
    currentEnv=${CI_ENVIRONMENT_NAME}
  fi

  # imageTag
  imageTag=$(echo $CI_COMMIT_SHA | cut -b 1-8)
  # notFixedValue（加入该字段，以使每次运行本脚本时deployment的定义都不一样，强制k8s对应用进行更新）
  notFixedValue="value-$(date +%Y%m%d%H%M%S)"
}

# 获取apollo中的ops配置
function getApolloOpsEnv() {
  echo "curl -s http://${apolloHost}/configs/${appId}/default/labor.ops"
  apolloOpsConfig=$(curl -s http://${apolloHost}/configs/${appId}/default/labor.ops |jq '.configurations')

  appDomain=$(echo ${apolloOpsConfig} | jq -r '.["ops.appDomain"]')
  appDomainReverseProxyUri=$(echo ${apolloOpsConfig} | jq -r '.["ops.appDomainReverseProxyUri"]')
  appCpuLimit=$(echo ${apolloOpsConfig} | jq -r '.["ops.appCpuLimit"]')
  appMemoryLimit=$(echo ${apolloOpsConfig} | jq -r '.["ops.appMemoryLimit"]')
  k8sReplicas=$(echo ${apolloOpsConfig} | jq -r '.["ops.k8sReplicas"]')
  k8sUpdateStrategy=$(echo ${apolloOpsConfig} | jq -r '.["ops.k8sUpdateStrategy"]')
  k8sNamespace=$(echo ${apolloOpsConfig} | jq -r '.["ops.k8sNamespace"]')
  autoReuseImage=$(echo ${apolloOpsConfig} | jq -r '.["ops.autoReuseImage"]')
}

# 用途：获取Html应用专用的环境变量
function getApolloHtmlCommonEnv() {
  echo "curl -s http://${apolloHost}/configs/${appId}/default/labor.html"
  apolloHtmlCommonConfig=$(curl -s http://${apolloHost}/configs/${appId}/default/labor.html |jq '.configurations')

  nodejsBuildCommand=$(echo ${apolloHtmlCommonConfig} | jq -r '.["html.nodejsBuildCommand"]')
  htmlPackageDirectory=$(echo ${apolloHtmlCommonConfig} | jq -r '.["html.htmlPackageDirectory"]')
}

# 检查环境变量
function checkEnv() {
  # appCpuLimit 校验
  if [ -z "`echo ${appCpuLimit} | grep -E -o '^([1-9][0-9]*|[0-9]+\.[1-9])$'`" ]; then
    echo "[ERROR] 属性 ops.appCpuLimit 值应为小数或正整数"
    exit 1
  fi
  # appMemoryLimit 校验
  if [ -z "`echo ${appMemoryLimit} | grep -E -o '^[1-9][0-9]*$'`" ]; then
    echo "[ERROR] 属性 ops.appMemoryLimit 值应为正整数"
    exit 1
  fi
  # appPort 检验
  if [ -z "`echo ${appPort} | grep -E -o '^[1-9][0-9]*$'`" ]; then
    echo "[ERROR] 属性 server.port 值应为正整数"
    exit 1
  fi
  # autoReuseImage 校验
  if [ -z "`echo ${autoReuseImage} | grep -E '^(true|false)$'`" ]; then
    echo "[ERROR] 属性 ops.autoReuseImage 设置错误。取值范围应为：true、false"
    exit 1
  fi
}

# nodejs 版本
function initNodejsVersion() {
  case "${nodejsVersion}" in
    "16.13.1")
      export PATH=${nodeHomePrefix}/v16.13.1/bin:$PATH
      ;;
    "18.20.5")
      export PATH=${nodeHomePrefix}/v18.20.5/bin:$PATH
      ;;
    "19.0.0")
      export PATH=${nodeHomePrefix}/v19.0.0/bin:$PATH
      ;;
    "20.18.1")
      export PATH=${nodeHomePrefix}/v20.18.1/bin:$PATH
      ;;
    "22.18.0")
      export PATH=${nodeHomePrefix}/v22.18.0/bin:$PATH
      ;;
    "24.14.0")
      export PATH=${nodeHomePrefix}/v24.14.0/bin:$PATH
      ;;
    *)
      echo "[ERROR] 错误的node.js版本号"
      exit 1
      ;;
  esac
}

# yarn 版本（版本号来自 initExternalParams 中的 yarnVersion；Classic 需先扩 PATH，Yarn 4+ 需先就绪 Node 再执行 corepack）
function initYarnVersion() {
  case "${yarnVersion}" in
    "v1.22.19")
      export PATH=${yarnHomePrefix}/${yarnVersion}/bin:$PATH
      ;;
    "v4.13.0")
      # Yarn 4 通过 Corepack 提供（Node 16.10+ 自带 corepack，需已执行 nodejsVersion）
      corepack enable
      if [ $? != 0 ]; then
        echo "[ERROR] corepack enable 失败"
        exit 1
      fi
      corepack prepare yarn@4.13.0 --activate
      if [ $? != 0 ]; then
        echo "[ERROR] corepack prepare yarn@4.13.0 失败"
        exit 1
      fi
      ;;
    *)
      echo "[ERROR] 错误的 yarn 版本号"
      exit 1
      ;;
  esac
}

# pnpm 版本（v9 及以下走独立安装路径，v10+ 通过 Corepack 激活，需在 initNodejsVersion 之后调用）
function initPnpmVersion() {
  case "${pnpmVersion}" in
    "9.14.4")
      export PATH=${pnpmHomePrefix}/v${pnpmVersion}/bin:$PATH
      ;;
    "10.30.2")
	  # pnpm 10 通过 Corepack 提供（Node 16.10+ 自带 corepack，需已执行 nodejsVersion）
      corepack enable
      if [ $? != 0 ]; then
        echo "[ERROR] corepack enable 失败"
        exit 1
      fi
      corepack prepare pnpm@${pnpmVersion} --activate
      if [ $? != 0 ]; then
        echo "[ERROR] corepack prepare pnpm@${pnpmVersion} 失败"
        exit 1
      fi
      ;;
    *)
      echo "[ERROR] 错误的 pnpm 版本号：${pnpmVersion}，支持的版本：9.14.4 / 9.15.4 / 10.10.0 / 10.11.0"
      exit 1
      ;;
  esac
}

# 用途：检查特定镜像是否存在
# 参数：镜像所在目录、应用所属环境/应用ID、镜像标签
function checkImageStatus(){
  imageDir=$1
  imageParName=$2
  imageTagName=$3
  headerData=$(curl -v -s https://${harborHost}/v2/${imageDir}/${imageParName}/tags/list 2>&1 |grep "Www-Authenticate")
  headerRealm=$(echo ${headerData}|awk -F'"' '{print $2}')
  headerService=$(echo ${headerData}|awk -F'"' '{print $4}')
  headerScope=$(echo ${headerData}|awk -F'"' '{print $6}')

  token=$(curl -s  -u  "${harborUsername}:${harborPassword}" "${headerRealm}?service=${headerService}&scope=${headerScope}"  | jq -r '.token')
  data=$(curl -s -H "Authorization: Bearer $token" -s -H "accept: application/json" https://${harborHost}/v2/${imageDir}/${imageParName}/tags/list)
  if echo "$data"|grep -q "\"${imageTagName}\"";then
    echo "200"
  else
    echo "404"
  fi
}

# 用途：检测镜像是否存在
# 返回值：0 代表存在镜像，1 代表不存在镜像
function checkImage() {
  # 检查当前环境是否存在镜像
  imageStatus=$(checkImageStatus "projects" "${currentEnv}/${appId}" "${imageTag}")
  if [ "${imageStatus}" == "200" ]; then
    echo "[INFO] 使用现有镜像：${appImage}"
    return 0
  fi
  return 1
}

# 用途：镜像构建
# 参数：完整镜像名称
function buildImage() {
  fullImageName="$1"

  # 检查当前环境是否存在镜像
  imageStatus=$(checkImageStatus "projects" "${currentEnv}/${appId}" "${imageTag}")
  if [ "${imageStatus}" == "200" ]; then
    echo "[INFO] 使用现有镜像：${appImage}"
    return 0
  fi

  echo "[INFO] 开始执行应用镜像构建"
  DOCKER_BUILDKIT=0 \
  docker build \
  --label "org.opencontainers.image.authors=${GITLAB_USER_EMAIL}" \
  --label "org.opencontainers.image.source=${CI_PROJECT_URL}" \
  -t ${fullImageName} .
  if [ $? != 0 ];then
    echo "[ERROR] 应用镜像构建失败"
    exit 1
  fi
  echo "[INFO] 镜像构建完成，推送镜像到镜像仓库"
  docker push ${fullImageName}
  imagesToRemove=$(docker images | grep -E "(dev|fws|fat|uat|prod)/${appId}\>" | awk '{print $3}')
  if [ -n "${imagesToRemove}" ]; then
    docker rmi ${imagesToRemove} 2>&1 >> /dev/null
  fi
}

# 用途：重用应用镜像
# 返回值：0 代表发现可重用镜像，1 代表未发现可重用镜像
function reuseImage() {
  # 循环检查其它环境是否存在镜像
  for env in `echo ${envList} | sed -r "s/${currentEnv}//g"`
  do
    imageStatus=$(checkImageStatus "projects" "${env}/${appId}" "${imageTag}")
    if [ "${imageStatus}" == "200" ]; then
      echo "[INFO] 发现${env}环境存在可用镜像，将其转置到当前环境"
      docker pull ${harborHost}/projects/${env}/${appId}:${imageTag}
      docker tag ${harborHost}/projects/${env}/${appId}:${imageTag} ${harborHost}/projects/${currentEnv}/${appId}:${imageTag}
      docker push ${harborHost}/projects/${currentEnv}/${appId}:${imageTag}
      docker rmi $(docker images | grep -E "(dev|fws|fat|uat)/${appId}\>" | awk '{print $1":"$2}')
      echo "[INFO] 使用现有镜像：${harborHost}/projects/${currentEnv}/${appId}:${imageTag}"
      return 0
    fi
  done
  return 1
}

# 用途：准备html应用镜像
function htmlBuild() {
  echo "[INFO] 使用版本：node.js ${nodejsVersion}，yarn ${yarnVersion}"
  echo "[INFO] 设置node最大内存限制为${nodeMaxOldSpaceSize}MB"
  export NODE_OPTIONS="--max-old-space-size=${nodeMaxOldSpaceSize}"
  echo "[INFO] 构建命令：${nodejsBuildCommand}"
  echo "[INFO] 开始执行构建"
  eval ${nodejsBuildCommand}
  if [ $? != '0' ]; then
    echo '[ERROR] 应用编译失败'
    exit 1
  fi
  for i in ${htmlPackageDirectory}
  do
    if [ ! -e "${i}" ]; then
      echo "[ERROR] 文件/目录 \"${i}\" 不存在"
      exit 1
    fi
  done
  # 根据要打包的文件(或目录)是一个还是多个分情况处理
  if [ -n "`echo ${htmlPackageDirectory} | grep -E '^(\s)*(\S)+(\s)*$'`" ]; then
    htmlResource=${htmlPackageDirectory}
  else
    rm -rf htmlResourceTmpDir
    mkdir htmlResourceTmpDir
    mv ${htmlPackageDirectory} htmlResourceTmpDir
    htmlResource='htmlResourceTmpDir'
  fi
  # 根据URI路径是否为/来分情况处理
  if [ "${appDomainReverseProxyUri}" == "/" ]; then
    cat > nginx.default.conf <<EOF
    server {
        listen       80;
        server_name  localhost;
        root   /usr/share/nginx/html;
        index  index.html index.htm;
        location / {
            try_files \$uri /index.html;
        }
    }
EOF
  else
    cat > nginx.default.conf <<EOF
    server {
      listen   80;
      server_name  localhost;
      index  index.html index.htm;


      location / {
        root   /usr/share/nginx/html;
        return 200;
      }
      location ${appDomainReverseProxyUri} {
        alias /usr/share/nginx/html/;
        try_files \$uri ${appDomainReverseProxyUri}/index.html;
      }
    }
EOF
  fi
  if [ -f "Dockerfile" ]; then
    echo "[INFO] 使用代码库中现有的Dockerfile"
  else
    echo "[INFO] 生成Dockerfile"
    cat > Dockerfile <<EOF
    FROM ${baseHtmlImage}
    COPY nginx.default.conf /etc/nginx/conf.d/default.conf
    COPY ${htmlResource} /usr/share/nginx/html/
EOF
  fi
  buildImage "${appImage}"
}

function prepareHtmlImage() {
  checkImage
  if [ $? != 0 ]; then
    htmlBuild
  fi
}

# 用途：k8s html应用部署模板
function k8sHtmlDeployment(){
kubectl --kubeconfig ${k8sConfig} apply -f - <<EOF
apiVersion: apps/v1
kind: Deployment
metadata:
  name: ${appId}
  namespace: ${k8sNamespace}
spec:
  replicas: ${k8sReplicas}
  strategy:
    type: RollingUpdate
    rollingUpdate:
      maxSurge: 25%
      maxUnavailable: 25%
  selector:
    matchLabels:
      app: ${appId}
  template:
    metadata:
      labels:
        app: ${appId}
        notfixedvalue: ${notFixedValue}
    spec:
      terminationGracePeriodSeconds: 60
      restartPolicy: ${k8sRestartPolicy}
      containers:
      - name: ${appId}
        image: ${appImage}
        imagePullPolicy: Always
        ports:
        - containerPort: ${appPort}
        resources:
          limits:
            cpu: ${appCpuLimit}
            memory: ${appMemoryLimit}Mi
          requests:
            cpu: 0
            memory: 0
        livenessProbe:
          httpGet:
            path: /
            port: ${appPort}
          initialDelaySeconds: 5
          timeoutSeconds: 5
          successThreshold: 1
          failureThreshold: 3
        readinessProbe:
          httpGet:
            path: /
            port: ${appPort}
          initialDelaySeconds: 5
          timeoutSeconds: 5
          successThreshold: 1
          failureThreshold: 3
EOF
if [ $? != "0" ]; then
  echo "[ERROR] Deployment执行出错"
  exit 1
fi
}

# 用途：k8s Service和Ingress 应用部署模板
function k8sServiceAndIngress() {
  if [ "${appDomain}" != "null" ];then
    k8sService
    i=0
    for domain in ${appDomain}; do
      let "i = i + 1"
      if [ $i == 1 ]; then
        ingressName=${appId}
      else
        ingressName="${appId}-${i}"
      fi
      k8sIngress
    done
  fi
}

# 用途：k8s service模板
function k8sService() {
kubectl --kubeconfig ${k8sConfig} apply -f - <<EOF
apiVersion: v1
kind: Service
metadata:
  name: ${appId}
  namespace: "${k8sNamespace}"
  labels:
    app: ${appId}
spec:
  ports:
  - name: http
    protocol: TCP
    port: ${appPort}
    targetPort: ${appPort}
  selector:
    app: ${appId}
EOF
if [ $? != "0" ]; then
  echo "[ERROR] Service执行出错"
  exit 1
fi
}

# 用途：k8s ingress模板
function k8sIngress() {
  echo "[INFO] 当前项目使用URI：${appDomainReverseProxyUri}，域名：${domain}"
  kubectl --kubeconfig ${k8sConfig} apply -f - <<EOF
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: ${ingressName}
  namespace: "${k8sNamespace}"
  annotations:
    kubernetes.io/ingress.class: "traefik"
    # 如果需要去除路径前缀，取消下面的注释
    # traefik.ingress.kubernetes.io/router.middlewares: ${k8sNamespace}-strip-prefix@kubernetescrd
spec:
  rules:
  - host: ${domain}
    http:
      paths:
      - path: ${appDomainReverseProxyUri}
        pathType: Prefix
        backend:
          service:
            name: ${appId}
            port:
              number: ${appPort}
EOF
  if [ $? != "0" ]; then
    echo "[ERROR] Ingress执行出错"
    exit 1
  fi
}


# 用途：应用失败日志输出
function appFailLog() {
  echo "[INFO] 应用部署失败，请查看应用启动日志定位问题"
}

# 用途：主函数
function main() {
  initExternalParams
  initEnvConfig
  getApolloOpsEnv
  getApolloHtmlCommonEnv
  checkEnv

  initNodejsVersion
  if [ "${packageManager}" == "pnpm" ]; then
    initPnpmVersion
  else
    initYarnVersion
  fi
  prepareHtmlImage
  k8sHtmlDeployment
  k8sServiceAndIngress

  echo "[INFO] 追踪应用部署状态 . . ."
  kubectl --kubeconfig ${k8sConfig} rollout status deployments ${appId} -n ${k8sNamespace} --timeout=4m
  if [ $? != "0" ]; then
    appFailLog
    exit 1
  fi
}

main