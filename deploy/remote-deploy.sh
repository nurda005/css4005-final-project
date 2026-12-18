#!/bin/bash
# Запускается на сервере k3s через SSM (его вызывает scripts/deploy.sh)
set -euo pipefail
TAG=$1
export PATH=$PATH:/usr/local/bin KUBECONFIG=/etc/rancher/k3s/k3s.yaml
REGION=us-east-1
PREFIX=ci-nurdaulet-turlybek-0019
ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
BUCKET=$PREFIX-data-$ACCOUNT
REGISTRY=$ACCOUNT.dkr.ecr.$REGION.amazonaws.com

rm -rf /tmp/k8s && mkdir /tmp/k8s
aws s3 cp s3://$BUCKET/deploy/k8s /tmp/k8s --recursive --region $REGION --only-show-errors
/usr/local/bin/ecr-refresh.sh
sed -i "s#IMAGE_PLACEHOLDER#$REGISTRY/$PREFIX-app:$TAG#; s#VERSION_PLACEHOLDER#$TAG#" /tmp/k8s/*.yaml
kubectl apply -f /tmp/k8s

if ! kubectl -n app rollout status deployment/guest-lectures --timeout=180s; then
  echo "ROLLOUT FAILED: rolling back to the previous version"
  kubectl -n app rollout undo deployment/guest-lectures
  kubectl -n app rollout status deployment/guest-lectures --timeout=180s || true
  kubectl -n app get pods -o wide
  exit 1
fi

kubectl -n app get pods -o wide
kubectl -n app get hpa
