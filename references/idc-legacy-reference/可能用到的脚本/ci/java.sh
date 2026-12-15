#!/bin/bash

# ============================================================
# 内部固定配置 - 环境无关（所有环境共用）
# ============================================================

# K8s 重启策略
k8sRestartPolicy='Always'

# 环境列表（用于镜像重用检索）
envList='dev fws fat uat prod'

# Java 安装路径前缀
javaHomePrefix='/opt/jvm'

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
      # Harbor 镜像仓库
      harborHost='harbor.bt.com'
      harborUsername='admin'
      harborPassword='CHANGE_ME_HARBOR_PASSWORD'
      # Consul 服务发现
      consulVersion='1.19.2'
      consulRetryJoin='-retry-join=consul.fws.bt.com'
      consulEncryptKey=''
      # Apollo 配置中心
      apolloHost='apollo-configservice.fws.bt.com'
      # K8s
      k8sConfig='/home/gitlab-runner/.kube/dev-config'
      ;;
    "fat")
      # Harbor 镜像仓库
      harborHost='harbor.bt.com'
      harborUsername='admin'
      harborPassword='CHANGE_ME_HARBOR_PASSWORD'
      # Consul 服务发现
      consulVersion='1.19.2'
      consulRetryJoin='-retry-join=consul.fat.bt.com'
      consulEncryptKey=''
      # Apollo 配置中心
      apolloHost='apollo-configservice.fat.bt.com'
      # K8s
      k8sConfig='/home/gitlab-runner/.kube/dev-config'
      ;;
    "uat")
      # Harbor 镜像仓库
      harborHost='harbor.bt.com'
      harborUsername='admin'
      harborPassword='CHANGE_ME_HARBOR_PASSWORD'
      # Consul 服务发现
      consulVersion='1.19.2'
      consulRetryJoin='-retry-join=consul.uat.bt.com'
      consulEncryptKey=''
      # Apollo 配置中心
      apolloHost='apollo-configservice.uat.bt.com'
      # K8s
      k8sConfig='/home/gitlab-runner/.kube/dev-config'
      ;;
    "prod")
      echo "[ERROR] 此runner不可允许此环境: ${currentEnv}"
      exit 1
      ;;
    *)
      echo "[ERROR] 不支持的环境: ${currentEnv}"
      exit 1
      ;;
  esac

  # 派生值（依赖环境配置，统一在此计算）
  extWh="${harborHost}/ext-wh"
  filebeatImage="${extWh}/docker.io/elastic/filebeat:8.3.1"
  appImage="${harborHost}/projects/${currentEnv}/${appId}:${imageTag}"
  # consul 加密参数（consulEncryptKey 为空则不启用 gossip 加密）
  if [ -n "${consulEncryptKey}" ]; then
    consulEncryptOpt="-encrypt='${consulEncryptKey}'"
  else
    consulEncryptOpt=""
  fi
}

# ============================================================
# 外部传入配置（CI/CD 环境变量统一在此解析）
# ============================================================
# 使用到的 CI 变量：
#   JAVA_V             - Java 版本号（8/11/17/21）
#   APP_ID             - 应用ID（可选，默认取 CI_PROJECT_NAME）
#   APP_SUB_DIR        - 应用子目录（可选，默认为 "."）
#   CI_ENVIRONMENT_NAME - 部署目标环境
#   CI_COMMIT_SHA      - Git commit SHA（取前8位作为镜像tag）
#   CI_PROJECT_NAME    - GitLab 项目名称
#   CI_PROJECT_DIR     - GitLab 项目目录
#   CI_PROJECT_URL     - GitLab 项目URL
#   GITLAB_USER_EMAIL  - 提交者邮箱

function initExternalParams() {
  # java version
  javaVersion=${JAVA_V}

  # imageTag
  imageTag=$(echo $CI_COMMIT_SHA | cut -b 1-8)
  # notFixedValue（加入该字段，以使每次运行本脚本时deployment的定义都不一样，强制k8s对应用进行更新）
  notFixedValue="value-$(date +%Y%m%d%H%M%S)"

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

  # appSubDir
  if [ x${APP_SUB_DIR} == x ]; then
    appSubDir="."
  else
    appSubDir="./${APP_SUB_DIR}"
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

# 获取apollo中的java项目的通用配置
function getApolloJavaCommonEnv() {
  echo "curl -s http://${apolloHost}/configs/${appId}/default/labor.java"
  apolloJavaCommonConfig=$(curl -s http://${apolloHost}/configs/${appId}/default/labor.java |jq '.configurations')

  mavenBuildCommand=$(echo ${apolloJavaCommonConfig} | jq -r '.["java.mavenBuildCommand"]')
  javaCmdOptions=$(echo ${apolloJavaCommonConfig} | jq -r '.["java.javaCmdOptions"]')
  appHealthUri=$(echo ${apolloJavaCommonConfig} | jq -r '.["java.appHealthUri"]')
  consulDatacenter=$(echo ${apolloJavaCommonConfig} | jq -r '.["java.consulDatacenter"]')
  filebeatConfigMap=$(echo ${apolloJavaCommonConfig} | jq -r '.["java.filebeatConfigMap"]')
  logIndex=$(echo ${apolloJavaCommonConfig} | jq -r '.["java.logIndex"]')
  supportPinpoint=$(echo ${apolloJavaCommonConfig} | jq -r '.["java.supportPinpoint"]')

  # 根据预设的内存值，设置最大最小内存值
  if [ "${appMemoryLimit}" = "false" ];then # 不启用
    containerMaxMemory=4096
    containerMinMemory=1024
    jvmMaxMemory=2048
    jvmMinMemory=1024
  else
    containerMaxMemory=$((appMemoryLimit * 2))
    containerMinMemory=$((appMemoryLimit / 2))
    jvmMaxMemory=${appMemoryLimit}
    jvmMinMemory=$((appMemoryLimit / 2))
  fi
  echo "[INFO] 当前JVM内存配置：-Xms${jvmMinMemory}m -Xmx${jvmMaxMemory}m"
  echo "[INFO] 当前容器内存配置：requests: ${containerMinMemory}m limits: ${containerMaxMemory}m"

  # 根据滚动更新策略来判定容器停止前所需执行的操作(解注册consul服务)
  if [ "${k8sUpdateStrategy}" = "RollingUpdate" ];then
    preStopCommand='["/bin/sh","-c","./deregister.sh"]'
  else
    preStopCommand='["/bin/sh","-c","echo"]'
  fi

  # javaCmdOptions + jvmMaxMemory + jvmMinMemory + apollo
  if [ -n "`echo ${javaCmdOptions} | grep -E -o '\-Xmx|\-Xms'`" ]; then
    echo "[ERROR] 请勿在属性 ops.javaCmdOptions 中设置jvm内存选项(-Xmx、-Xms)"
    exit 1
  fi
  javaCmdOptions="${javaCmdOptions} -Xmx${jvmMaxMemory}m -Xms${jvmMinMemory}m -Dapp.id=${appId} -Dapollo.meta=http://${apolloHost}"

  # javaCmdOptions + supportPinpoint
  if [ "${supportPinpoint}" == "true" ]; then
    javaCmdOptions="${javaCmdOptions} -Dpinpoint.applicationName=$(echo ${appId}|rev|cut -c -19|rev|sed "s/^-//g;s/$/.${currentEnv}/g") -javaagent:/app/lib/pinpoint-bootstrap.jar"
  fi
}

# 获取服务端口配置
function getAppPortEnv() {
  echo "curl -s http://${apolloHost}/configs/${appId}/default/application"
  apolloApplicationConfig=$(curl -s http://${apolloHost}/configs/${appId}/default/application | jq '.configurations')

  appPort=$(echo ${apolloApplicationConfig} | jq -r '.["server.port"]')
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

# java 版本
function initJavaVersion() {
  case "${javaVersion}" in
    8|11|17|21)
      export JAVA_HOME="${javaHomePrefix}/java-${javaVersion}"
      export baseJavaImage="${extWh}/docker.io/eclipse-temurin:${javaVersion}-jre"
      ;;
    *)
      echo "[ERROR] 不支持的java版本号"
      exit 1
      ;;
  esac
  export PATH=${JAVA_HOME}/bin:$PATH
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
      docker rmi "$(docker images | grep -E "(dev|fws|fat|uat)/${appId}\>" | awk '{print $1":"$2}')"
      echo "[INFO] 使用现有镜像：${harborHost}/projects/${currentEnv}/${appId}:${imageTag}"
      return 0
    fi
  done
  return 1
}

# 用途：镜像构建
# 参数：完整镜像名称
function buildImage() {
  fullImageName="$1"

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

  echo "[INFO] 推送镜像到镜像仓库完成，开始删除本地镜像"
  imagesToRemove=$(docker images | grep -E "/${appId}\>" | awk '{print $3}')
  if [ -n "${imagesToRemove}" ]; then
    docker rmi ${imagesToRemove} >> /dev/null 2>&1
  fi
}

# 用途：java应用构建(maven编译和生成镜像)
function javaBuild() {
  echo "[INFO] 使用版本：java ${javaVersion}"
  if [ "$(ls ${appSubDir}/target/*.jar 2> /dev/null | wc -l)" != 0 ]; then
    echo "[INFO] 发现jar包，跳过maven构建阶段"
  else
    echo "[INFO] 构建命令：${mavenBuildCommand}"
    echo "[INFO] 开始执行maven构建"
    eval ${mavenBuildCommand}
    if [ $? != "0" ]; then
      echo "[ERROR] maven编译失败"
      exit 1
    fi
  fi
  echo "[INFO] 应用启动命令：java ${javaCmdOptions} -jar /app/app.jar"
  if [ -f "${appSubDir}/Dockerfile" ]; then
    echo "[INFO] 使用代码库中现有的Dockerfile"
    cd "${appSubDir}" || { echo "[ERROR] 无法切换到目录 ${appSubDir}"; exit 1; }
  else
    echo "[INFO] 生成Dockerfile"
    cat > Dockerfile <<EOF
    FROM ${baseJavaImage}
    COPY ${appSubDir}/target/*.jar /app/app.jar
    CMD java \${JAVA_OPTS} -jar /app/app.jar
EOF
  fi
  buildImage "${appImage}"
  cd "${CI_PROJECT_DIR}" || { echo "[ERROR] 无法切换到目录 ${CI_PROJECT_DIR}"; exit 1; }
}

# 用途：准备java应用镜像
function prepareJavaImage() {
  if [ "${autoReuseImage}" == "true" ]; then
    checkImage
    if [ $? != 0 ]; then
      reuseImage
      if [ $? != 0 ]; then
        javaBuild
      fi
    fi
  else
    checkImage
    if [ $? != 0 ]; then
      javaBuild
    fi
  fi
}

# 用途：k8s java应用部署模板
function k8sJavaDeployment() {
kubectl --kubeconfig ${k8sConfig} apply -f - <<EOF
apiVersion: apps/v1
kind: Deployment
metadata:
  name: ${appId}
  namespace: ${k8sNamespace}
spec:
  replicas: ${k8sReplicas}
  strategy:
    type: ${k8sUpdateStrategy}
  selector:
    matchLabels:
      app: ${appId}
  template:
    metadata:
      labels:
        app: ${appId}
        notfixedvalue: ${notFixedValue}
    spec:
      terminationGracePeriodSeconds: 180
      restartPolicy: ${k8sRestartPolicy}
      containers:
      - name: consul-agent
        image: ${extWh}/docker.io/hashicorp/consul:${consulVersion}
        command: ["/bin/sh", "-c", "consul agent ${consulEncryptOpt} -data-dir /var/consul -datacenter=${consulDatacenter} ${consulRetryJoin}"]
        ports:
        - containerPort: 8500
      - name: filebeat
        image: ${filebeatImage}
        env:
        - name: ENV
          value: "${k8sNamespace}"
        - name: POD_IP
          valueFrom:
            fieldRef:
              fieldPath: status.podIP
        - name: LOGTYPE
          value: "${logIndex}"
        volumeMounts:
        - name: logdir
          mountPath: /app/logs
        - name: filebeat-config
          mountPath: "/usr/share/filebeat/filebeat.yml"
          subPath: filebeat.yml
      - name: ${appId}
        image: ${appImage}
        imagePullPolicy: Always
        ports:
        - containerPort: ${appPort}
        resources:
          limits:
            cpu: ${appCpuLimit}
            memory: ${containerMaxMemory}Mi
          requests:
            cpu: 0.1
            memory: ${containerMinMemory}Mi
        env:
        - name: TZ
          value: "Asia/Shanghai"
        - name: ENV
          value: "${currentEnv}"
        - name: POD_IP
          valueFrom:
            fieldRef:
              fieldPath: status.podIP
        - name: JAVA_OPTS
          value: "${javaCmdOptions}"
        lifecycle:
          preStop:
            exec:
              command: ${preStopCommand}
        livenessProbe:
          httpGet:
            path: ${appHealthUri}
            port: ${appPort}
          initialDelaySeconds: 10
          periodSeconds: 10
          timeoutSeconds: 3
          successThreshold: 1
          failureThreshold: 18
        readinessProbe:
          httpGet:
            path: ${appHealthUri}
            port: ${appPort}
          initialDelaySeconds: 10
          periodSeconds: 10
          timeoutSeconds: 3
          successThreshold: 1
          failureThreshold: 18
        volumeMounts:
          - name: logdir
            mountPath: /app/logs
      volumes:
      - name: logdir
        emptyDir: {}
      - name: filebeat-config
        configMap:
          name: ${filebeatConfigMap}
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
  for i in {1..6};do echo " " ;done
    echo "[INFO] 应用部署失败，请查看以下应用启动日志"
    # 应用失败数量
    failNumber=`kubectl --kubeconfig ${k8sConfig} get pods -n ${k8sNamespace} |grep -i "^${appId}"|grep "2/3" |wc -l`
    if [ ${failNumber} -eq 1 ];then
      appPodName=`kubectl --kubeconfig ${k8sConfig} get pods -n ${k8sNamespace} |grep -i "^${appId}"|grep "2/3"|awk '{print $1}'`
      kubectl --kubeconfig ${k8sConfig} logs -f --tail 300 ${appPodName} -c  ${appId} -n ${k8sNamespace}
    else
      appPodName=`kubectl --kubeconfig ${k8sConfig} get pod -n ${k8sNamespace} --sort-by='{.metadata.creationTimestamp}' |grep -i "^${appId}"|tail -n 1|awk '{print $1}'`
      kubectl --kubeconfig ${k8sConfig} logs -f --tail 300 ${appPodName} -c  ${appId} -n ${k8sNamespace}
    fi 
    echo "[INFO] 应用部署失败，请查看以上应用启动日志定位问题"
}

# 用途：主函数
function main() {
  initExternalParams
  initEnvConfig
  getApolloOpsEnv
  getApolloJavaCommonEnv
  getAppPortEnv
  checkEnv

  initJavaVersion
  prepareJavaImage
  k8sJavaDeployment
  k8sServiceAndIngress

  echo "[INFO] 追踪应用部署状态 . . ."
  kubectl --kubeconfig ${k8sConfig} rollout status deployments ${appId} -n ${k8sNamespace} --timeout=4m
  if [ $? != "0" ]; then
    appFailLog
    exit 1
  fi
}

main
