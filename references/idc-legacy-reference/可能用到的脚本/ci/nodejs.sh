#!/bin/bash

# ============================================================
# 内部固定配置 - 环境无关（所有环境共用）
# ============================================================

# K8s 重启策略
k8sRestartPolicy='Always'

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
# 内部固定配置 - 环境相关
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
      harborHost='harbor.yc.com'
      harborUsername='admin'
      harborPassword='CHANGE_ME_HARBOR_PASSWORD'
      apolloHost='apollo-configservice.yc.com:8080'
      k8sConfig='/home/gitlab-runner/.kube/prod-config'
      ;;
    *)
      echo "[ERROR] 不支持的环境: ${currentEnv}"
      exit 1
      ;;
  esac

  baseNodeImage="${harborHost}/ext-wh/docker.io/node:${nodejsVersion}-alpine"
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
  nodejsVersion=${NODEJS_V}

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

  if [ x${APP_ID} == x ]; then
    appId=${CI_PROJECT_NAME}
  else
    appId=${APP_ID}
  fi
  if [ -z "$(echo ${appId} | grep -E -o '^[a-z0-9]([-a-z0-9]*[a-z0-9])?$')" ]; then
    echo "[ERROR] 应用ID \"${appId}\" 不符合规范。它只能由小写字母、数字、短横线(-)组成，并以小写字母或数字开始和结尾。"
    exit 1
  fi

  if [ x${CI_ENVIRONMENT_NAME} == x ]; then
    echo "[ERROR] 未设置应用部署到哪个环境，CI_ENVIRONMENT_NAME 环境变量为空"
    exit 1
  elif [ "${CI_ENVIRONMENT_NAME}" == "dev" ]; then
    echo "[WARNING] DEV不发布。"
    exit 1
  else
    currentEnv=${CI_ENVIRONMENT_NAME}
  fi

  imageTag=$(echo $CI_COMMIT_SHA | cut -b 1-8)
  notFixedValue="value-$(date +%Y%m%d%H%M%S)"
}

# 获取apollo中的ops配置
function getApolloOpsEnv() {
  echo "curl -s http://${apolloHost}/configs/${appId}/default/labor.ops"
  apolloOpsConfig=$(curl -s "http://${apolloHost}/configs/${appId}/default/labor.ops" | jq '.configurations')
  if [ -z "${apolloOpsConfig}" ] || [ "${apolloOpsConfig}" == "null" ]; then
    echo "[ERROR] 从 Apollo 获取 labor.ops 配置失败，请检查 Apollo 服务是否可用"
    exit 1
  fi

  appDomain=$(echo ${apolloOpsConfig} | jq -r '.["ops.appDomain"]')
  appDomainReverseProxyUri=$(echo ${apolloOpsConfig} | jq -r '.["ops.appDomainReverseProxyUri"]')
  appCpuLimit=$(echo ${apolloOpsConfig} | jq -r '.["ops.appCpuLimit"]')
  appMemoryLimit=$(echo ${apolloOpsConfig} | jq -r '.["ops.appMemoryLimit"]')
  k8sReplicas=$(echo ${apolloOpsConfig} | jq -r '.["ops.k8sReplicas"]')
  k8sUpdateStrategy=$(echo ${apolloOpsConfig} | jq -r '.["ops.k8sUpdateStrategy"]')
  k8sNamespace=$(echo ${apolloOpsConfig} | jq -r '.["ops.k8sNamespace"]')
  autoReuseImage=$(echo ${apolloOpsConfig} | jq -r '.["ops.autoReuseImage"]')
}

# 获取 Node.js 后端应用专用的配置
# Apollo 命名空间：labor.nodejs
# 必填项：
#   nodejs.appPort              - 应用监听端口，如 3010
#   nodejs.nodejsBuildCommand   - 构建命令，如 pnpm build
# 可选项：
#   nodejs.healthCheckPath      - 健康检查路径，默认 /health
#   nodejs.jsPackageDirectory   - 构建产物目录，默认 dist
#   env.<KEY>=<VALUE>           - 运行时环境变量，会注入到容器中
#                                 示例：env.GITLAB_SECRET=xxx
#                                       env.KEYCLOAK_URL=http://keycloak.yc.com:8080
function getApolloNodejsCommonEnv() {
  echo "curl -s http://${apolloHost}/configs/${appId}/default/labor.nodejs"
  apolloNodejsConfig=$(curl -s "http://${apolloHost}/configs/${appId}/default/labor.nodejs" | jq '.configurations')
  if [ -z "${apolloNodejsConfig}" ] || [ "${apolloNodejsConfig}" == "null" ]; then
    echo "[ERROR] 从 Apollo 获取 labor.nodejs 配置失败，请检查 Apollo 服务是否可用"
    exit 1
  fi

  appPort=$(echo ${apolloNodejsConfig} | jq -r '.["nodejs.appPort"]')
  nodejsBuildCommand=$(echo ${apolloNodejsConfig} | jq -r '.["nodejs.nodejsBuildCommand"]')
  healthCheckPath=$(echo ${apolloNodejsConfig} | jq -r '.["nodejs.healthCheckPath"] // "/health"')
  jsPackageDirectory=$(echo ${apolloNodejsConfig} | jq -r '.["nodejs.jsPackageDirectory"] // "dist"')
}

# 从 Apollo labor.nodejs 中提取所有 env.* 键，生成 K8s Deployment 的 env 段 YAML
function buildEnvVarsYaml() {
  envVarsYaml=""
  envKeys=$(echo ${apolloNodejsConfig} | jq -r 'keys[]' | grep '^env\.')
  for key in ${envKeys}; do
    varName=$(echo ${key} | sed 's/^env\.//')
    varValue=$(echo ${apolloNodejsConfig} | jq -r ".\"${key}\"")
    envVarsYaml="${envVarsYaml}
        - name: ${varName}
          value: \"${varValue}\""
  done
}

# 检查环境变量
function checkEnv() {
  if [ -z "`echo ${appCpuLimit} | grep -E -o '^([1-9][0-9]*|[0-9]+\.[1-9])$'`" ]; then
    echo "[ERROR] 属性 ops.appCpuLimit 值应为小数或正整数"
    exit 1
  fi
  if [ -z "`echo ${appMemoryLimit} | grep -E -o '^[1-9][0-9]*$'`" ]; then
    echo "[ERROR] 属性 ops.appMemoryLimit 值应为正整数"
    exit 1
  fi
  if [ -z "`echo ${appPort} | grep -E -o '^[1-9][0-9]*$'`" ]; then
    echo "[ERROR] 属性 nodejs.appPort 值应为正整数"
    exit 1
  fi
  if [ -z "`echo ${autoReuseImage} | grep -E '^(true|false)$'`" ]; then
    echo "[ERROR] 属性 ops.autoReuseImage 设置错误。取值范围应为：true、false"
    exit 1
  fi
  if [ -z "${nodejsBuildCommand}" ] || [ "${nodejsBuildCommand}" == "null" ]; then
    echo "[ERROR] 属性 nodejs.nodejsBuildCommand 不能为空"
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

function initYarnVersion() {
  case "${yarnVersion}" in
    "v1.22.19")
      export PATH=${yarnHomePrefix}/${yarnVersion}/bin:$PATH
      ;;
    "v4.13.0")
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

function initPnpmVersion() {
  case "${pnpmVersion}" in
    "9.14.4")
      export PATH=${pnpmHomePrefix}/v${pnpmVersion}/bin:$PATH
      ;;
    "10.30.2")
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
      echo "[ERROR] 错误的 pnpm 版本号：${pnpmVersion}"
      exit 1
      ;;
  esac
}

# 检查特定镜像是否存在
function checkImageStatus(){
  imageDir=$1
  imageParName=$2
  imageTagName=$3
  headerData=$(curl -v -s https://${harborHost}/v2/${imageDir}/${imageParName}/tags/list 2>&1 | grep "Www-Authenticate")
  headerRealm=$(echo ${headerData} | awk -F'"' '{print $2}')
  headerService=$(echo ${headerData} | awk -F'"' '{print $4}')
  headerScope=$(echo ${headerData} | awk -F'"' '{print $6}')

  token=$(curl -s -u "${harborUsername}:${harborPassword}" "${headerRealm}?service=${headerService}&scope=${headerScope}" | jq -r '.token')
  data=$(curl -s -H "Authorization: Bearer $token" -H "accept: application/json" https://${harborHost}/v2/${imageDir}/${imageParName}/tags/list)
  if echo "$data" | grep -q "\"${imageTagName}\""; then
    echo "200"
  else
    echo "404"
  fi
}

function checkImage() {
  imageStatus=$(checkImageStatus "projects" "${currentEnv}/${appId}" "${imageTag}")
  if [ "${imageStatus}" == "200" ]; then
    echo "[INFO] 使用现有镜像：${appImage}"
    return 0
  fi
  return 1
}

function buildImage() {
  fullImageName="$1"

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
  if [ $? != 0 ]; then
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

function reuseImage() {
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

# 用途：构建 Node.js 后端应用镜像
# Dockerfile 使用 Node.js 基础镜像，不含 nginx
function nodejsBuild() {
  echo "[INFO] 使用版本：node.js ${nodejsVersion}，包管理器：${packageManager}"
  echo "[INFO] 设置node最大内存限制为${nodeMaxOldSpaceSize}MB"
  export NODE_OPTIONS="--max-old-space-size=${nodeMaxOldSpaceSize}"
  echo "[INFO] 构建命令：${nodejsBuildCommand}"
  echo "[INFO] 开始执行构建"
  eval ${nodejsBuildCommand}
  if [ $? != '0' ]; then
    echo '[ERROR] 应用编译失败'
    exit 1
  fi

  if [ ! -d "${jsPackageDirectory}" ]; then
    echo "[ERROR] 构建产物目录 ${jsPackageDirectory}/ 不存在，请检查构建命令"
    exit 1
  fi

  if [ -f "Dockerfile" ]; then
    echo "[INFO] 使用代码库中现有的Dockerfile"
  else
    echo "[INFO] 生成Dockerfile"
    if [ "${packageManager}" == "pnpm" ]; then
      cat > Dockerfile <<EOF
FROM ${baseNodeImage}
WORKDIR /app
COPY package.json pnpm-lock.yaml ./
RUN corepack enable && corepack prepare pnpm@${pnpmVersion} --activate && pnpm install --frozen-lockfile --prod
COPY ${jsPackageDirectory}/ ./${jsPackageDirectory}/
EXPOSE ${appPort}
CMD ["node", "${jsPackageDirectory}/index.js"]
EOF
    else
      cat > Dockerfile <<EOF
FROM ${baseNodeImage}
WORKDIR /app
COPY package.json yarn.lock ./
RUN corepack enable && corepack prepare yarn@${yarnVersion} --activate && yarn install --frozen-lockfile --production
COPY ${jsPackageDirectory}/ ./${jsPackageDirectory}/
EXPOSE ${appPort}
CMD ["node", "${jsPackageDirectory}/index.js"]
EOF
    fi
  fi

  buildImage "${appImage}"
}

function prepareNodejsImage() {
  checkImage
  if [ $? != 0 ]; then
    if [ "${autoReuseImage}" == "true" ]; then
      reuseImage
      if [ $? != 0 ]; then
        nodejsBuild
      fi
    else
      nodejsBuild
    fi
  fi
}

# 用途：k8s Node.js 后端应用部署模板
function k8sNodejsDeployment() {
  buildEnvVarsYaml

  if [ "${k8sUpdateStrategy}" == "Recreate" ]; then
    strategyYaml="  strategy:
    type: Recreate"
  else
    strategyYaml="  strategy:
    type: RollingUpdate
    rollingUpdate:
      maxSurge: 25%
      maxUnavailable: 25%"
  fi

kubectl --kubeconfig ${k8sConfig} apply -f - <<EOF
apiVersion: apps/v1
kind: Deployment
metadata:
  name: ${appId}
  namespace: ${k8sNamespace}
spec:
  replicas: ${k8sReplicas}
${strategyYaml}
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
        env:
        - name: APP_ENV
          value: "${currentEnv}"
        - name: APOLLO_META
          value: "${apolloHost}"
        - name: APOLLO_APP_ID
          value: "${appId}"${envVarsYaml}
        resources:
          limits:
            cpu: ${appCpuLimit}
            memory: ${appMemoryLimit}Mi
          requests:
            cpu: 0
            memory: 0
        livenessProbe:
          httpGet:
            path: ${healthCheckPath}
            port: ${appPort}
          initialDelaySeconds: 10
          timeoutSeconds: 5
          successThreshold: 1
          failureThreshold: 3
        readinessProbe:
          httpGet:
            path: ${healthCheckPath}
            port: ${appPort}
          initialDelaySeconds: 10
          timeoutSeconds: 5
          successThreshold: 1
          failureThreshold: 3
EOF
  if [ $? != "0" ]; then
    echo "[ERROR] Deployment执行出错"
    exit 1
  fi
}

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

function k8sServiceAndIngress() {
  if [ "${appDomain}" != "null" ]; then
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

function appFailLog() {
  echo "[INFO] 应用部署失败，请查看应用启动日志定位问题"
}

function main() {
  initExternalParams
  initEnvConfig
  getApolloOpsEnv
  getApolloNodejsCommonEnv
  checkEnv

  initNodejsVersion
  if [ "${packageManager}" == "pnpm" ]; then
    initPnpmVersion
  else
    initYarnVersion
  fi

  prepareNodejsImage
  k8sNodejsDeployment
  k8sServiceAndIngress

  echo "[INFO] 追踪应用部署状态 . . ."
  kubectl --kubeconfig ${k8sConfig} rollout status deployments ${appId} -n ${k8sNamespace} --timeout=4m
  if [ $? != "0" ]; then
    appFailLog
    exit 1
  fi
}

main
