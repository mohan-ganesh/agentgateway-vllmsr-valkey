#!/usr/bin/env bash
set -euo pipefail

PROJECT_ID="${PROJECT_ID:?Set PROJECT_ID}"
REGION="${REGION:-us-central1}"
REPO="${REPO:-ai-gateway}"
SA_NAME="${SA_NAME:-agentgateway-runtime}"

echo "==> Enabling GCP APIs in ${PROJECT_ID}"
gcloud services enable \
  run.googleapis.com \
  aiplatform.googleapis.com \
  secretmanager.googleapis.com \
  artifactregistry.googleapis.com \
  cloudbuild.googleapis.com \
  --project "${PROJECT_ID}"

echo "==> Ensuring Artifact Registry repo: ${REPO} (${REGION})"
gcloud artifacts repositories describe "${REPO}" --location "${REGION}" --project "${PROJECT_ID}" >/dev/null 2>&1 || \
  gcloud artifacts repositories create "${REPO}" \
    --repository-format=docker \
    --location "${REGION}" \
    --project "${PROJECT_ID}"

echo "==> Ensuring runtime service account: ${SA_NAME}"
SA="${SA_NAME}@${PROJECT_ID}.iam.gserviceaccount.com"
gcloud iam service-accounts describe "${SA}" --project "${PROJECT_ID}" >/dev/null 2>&1 || \
  gcloud iam service-accounts create "${SA_NAME}" --project "${PROJECT_ID}"

for role in roles/aiplatform.user roles/secretmanager.secretAccessor; do
  gcloud projects add-iam-policy-binding "${PROJECT_ID}" \
    --member "serviceAccount:${SA}" \
    --role "${role}" \
    --condition=None >/dev/null
done

echo "==> Setup complete. Grant Cloud Build SA roles/run.admin and roles/iam.serviceAccountUser on ${SA}."
echo "==> Next: gcloud builds submit . --config deploy/cloud-run/cloudbuild.yaml --project ${PROJECT_ID}"