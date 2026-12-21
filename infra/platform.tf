# What this job takes from the ai-assistant stack (that repo's infra/), found by name.
# After ai-assistant is destroyed and applied again these IDs change: run terraform apply here too.

data "aws_vpc" "main" {
  tags = { Name = "ai-assistant" }
}

data "aws_subnet" "public_a" {
  vpc_id = data.aws_vpc.main.id
  tags   = { Name = "ai-assistant-public-a" }
}

data "aws_subnet" "public_b" {
  vpc_id = data.aws_vpc.main.id
  tags   = { Name = "ai-assistant-public-b" }
}

# No inbound; allowed into the database (ai-assistant network.tf)
data "aws_security_group" "ingest" {
  vpc_id = data.aws_vpc.main.id
  name   = "ai-assistant-ingest"
}

# Database address and password, written by ai-assistant (settings.tf). Only its ARN is used here:
# ECS reads the value when the task starts, so it never lands in this configuration's state
locals {
  database_url_arn = "arn:aws:ssm:us-east-2:665651551684:parameter/ai-assistant/DATABASE_URL"
}

# The GitHub connection made by hand once (shared with ai-assistant)
data "aws_codestarconnections_connection" "github" {
  name = "ai-assistant"
}
