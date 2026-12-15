#!/bin/sh

PORT=$(netstat -ntpl|grep java|awk '{print $4}'|awk -F: '{print $2}')

# GET–Service ID
S_ID=$(curl -s  http://127.0.0.1:${PORT}/actuator/consul|jq '.agentServices'|grep id |awk -F'"' '{print $4}')

# deregister
curl -s -X PUT http://127.0.0.1:8500/v1/agent/service/deregister/${S_ID}

# sleep 30s
sleep 30
