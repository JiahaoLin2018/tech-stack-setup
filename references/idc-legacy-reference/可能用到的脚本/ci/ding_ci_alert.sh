#!/bin/bash

# Set webhook URL
WEBHOOK_URL="https://oapi.dingtalk.com/robot/send?access_token=CHANGE_ME_DINGTALK_ACCESS_TOKEN"

# Check if argument is provided
if [ "$#" -ne 1 ]; then
  echo "Usage: $0 <success|fail>"
  exit 1
fi

# Define record file path
RECORD_FILE="/tmp/build_records.txt"

# Function to send alerts
send_alert() {
  local message=$1
  curl "$WEBHOOK_URL" -X POST -H 'Content-Type: application/json;charset=utf-8' -d "$message"
}

# Handle different cases
case $1 in
  fail)
    # Build failed, send alert and record
    echo "Build failed, sending alert..."
    
    # Prepare alert message
    alert_message=$(cat <<EOF
{
  "msgtype": "markdown",
  "markdown": {
    "title": "Alert: Build Failure Notification",
    "text": "#### **[$CI_PROJECT_NAME's Maven test failed to build]($CI_PROJECT_URL/pipelines/$CI_PIPELINE_ID)**\n\n> - **Commit Message**: $CI_COMMIT_MESSAGE\n> - **Committer Name**: $CI_COMMIT_AUTHOR\n> - **Commit Time**: $CI_COMMIT_TIMESTAMP\n\nPlease take necessary actions. For more details, click on the project name."
  },
  "at": {
    "isAtAll": false
  }
}
EOF
)
    send_alert "$alert_message"

    # Record failed build
    echo "$CI_PROJECT_NAME failed" >> "$RECORD_FILE"
    ;;
  success)
    # Build succeeded, check record file
    if grep -q "$CI_PROJECT_NAME failed" "$RECORD_FILE"; then
      echo "Build succeeded, sending alert..."

      # Prepare success alert message
      success_alert_message=$(cat <<EOF
{
  "msgtype": "markdown",
  "markdown": {
    "title": "Alert: Build Success Notification",
    "text": "#### **[$CI_PROJECT_NAME's Maven test passed and build succeeded]**\n\n> - **Commit Message**: $CI_COMMIT_MESSAGE\n> - **Committer Name**: $CI_COMMIT_AUTHOR\n> - **Commit Time**: $CI_COMMIT_TIMESTAMP\n\nBuild succeeded and ready for further operations."
  },
  "at": {
    "isAtAll": false
  }
}
EOF
)
      send_alert "$success_alert_message"

      # Clear record
      sed -i "/$CI_PROJECT_NAME failed/d" "$RECORD_FILE"
    else
      echo "No record of failed build found, not sending success alert."
    fi
    ;;
  *)
    echo "Invalid argument: $1. Expected 'success' or 'fail'."
    exit 1
    ;;
esac

exit 0
