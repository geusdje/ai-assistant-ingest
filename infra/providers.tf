# ai-assistant-ingest on AWS: once a day an ECS Fargate task reads the documents from S3, embeds them
# and writes them to the API's database. A push to main builds the image (CodePipeline -> CodeBuild).
# Terraform reads every .tf file in this folder as one configuration:
#   providers.tf  Terraform, state backend, AWS credentials
#   platform.tf   what this job uses from the ai-assistant stack (network, database access)
#   storage.tf    the documents bucket and the image registry
#   job.tf        the ECS task, its permissions, the daily schedule and the "run now" button
#   pipeline.tf   GitHub -> CodeBuild -> image in ECR
#   outputs.tf    names printed after apply
# Run from this folder: terraform init / plan / apply / destroy

terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  # Same state bucket as ai-assistant, its own key
  backend "s3" {
    bucket                   = "ai-assistant-tfstate-665651551684"
    key                      = "ai-assistant-ingest.tfstate"
    region                   = "us-east-2"
    use_lockfile             = true
    shared_credentials_files = ["../.secrets/aws-credentials"]
    profile                  = "ai-assistant"
  }
}

# Credentials come from the git-ignored .secrets folder (run terraform from this infra folder)
provider "aws" {
  region                   = "us-east-2"
  shared_credentials_files = ["../.secrets/aws-credentials"]
  profile                  = "ai-assistant"
}
