#!/bin/bash
# Использование: scripts/deploy.sh <тег-образа>
set -euo pipefail
TAG=${1:?укажите тег образа}
REGION=us-east-1
PREFIX=ci-nurdaulet-turlybek-0019
ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
BUCKET=$PREFIX-data-$ACCOUNT

aws s3 sync deploy/k8s s3://$BUCKET/deploy/k8s/ --delete --region $REGION --only-show-errors
aws s3 cp deploy/remote-deploy.sh s3://$BUCKET/deploy/remote-deploy.sh --region $REGION --only-show-errors

SERVER=$(aws ec2 describe-instances --region $REGION \
  --filters Name=tag:Name,Values=$PREFIX-k3s-server Name=instance-state-name,Values=running \
  --query 'Reservations[0].Instances[0].InstanceId' --output text)

ID=$(aws ssm send-command --region $REGION --instance-ids $SERVER \
  --document-name AWS-RunShellScript \
  --parameters commands="aws s3 cp s3://$BUCKET/deploy/remote-deploy.sh /tmp/rd.sh --region $REGION && bash /tmp/rd.sh $TAG" \
  --query Command.CommandId --output text)
echo "SSM command: $ID"

STATUS=Pending
for i in $(seq 1 60); do
  STATUS=$(aws ssm get-command-invocation --region $REGION --command-id $ID --instance-id $SERVER \
    --query Status --output text 2>/dev/null || echo Pending)
  case $STATUS in Success|Failed|Cancelled|TimedOut) break ;; esac
  sleep 10
done

aws ssm get-command-invocation --region $REGION --command-id $ID --instance-id $SERVER \
  --query StandardOutputContent --output text
aws ssm get-command-invocation --region $REGION --command-id $ID --instance-id $SERVER \
  --query StandardErrorContent --output text
echo "STATUS: $STATUS"
[ "$STATUS" = "Success" ]
