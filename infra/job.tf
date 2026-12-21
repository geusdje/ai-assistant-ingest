# ---------- The job: one ECS Fargate task that runs ingest.py and stops ----------

resource "aws_ecs_cluster" "main" {
  name = "ai-assistant" # just a group for tasks; free

  setting {
    name  = "containerInsights"
    value = "disabled" # extra metrics cost money; the task's own log is enough
  }
}

resource "aws_cloudwatch_log_group" "ingest" {
  name              = "/ecs/ai-assistant-ingest"
  retention_in_days = 14
}

# Used by ECS itself to start the task: pull the image, write the log, read DATABASE_URL from SSM
resource "aws_iam_role" "execution" {
  name = "ai-assistant-ingest-execution"
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Principal = { Service = "ecs-tasks.amazonaws.com" }, Action = "sts:AssumeRole" }]
  })
}

resource "aws_iam_role_policy_attachment" "execution" {
  role       = aws_iam_role.execution.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

resource "aws_iam_role_policy" "execution" {
  role = aws_iam_role.execution.id
  policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Action = "ssm:GetParameters", Resource = local.database_url_arn }]
  })
}

# Used by the code in the container: read the documents, nothing else
resource "aws_iam_role" "task" {
  name = "ai-assistant-ingest-task"
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Principal = { Service = "ecs-tasks.amazonaws.com" }, Action = "sts:AssumeRole" }]
  })
}

resource "aws_iam_role_policy" "task" {
  role = aws_iam_role.task.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Effect = "Allow", Action = "s3:ListBucket", Resource = aws_s3_bucket.docs.arn },
      { Effect = "Allow", Action = "s3:GetObject", Resource = "${aws_s3_bucket.docs.arn}/*" },
    ]
  })
}

resource "aws_ecs_task_definition" "ingest" {
  family                   = "ai-assistant-ingest"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = 2048 # 2 vCPU
  memory                   = 6144 # 6 GB: bge-m3 needs ~3 GB
  execution_role_arn       = aws_iam_role.execution.arn
  task_role_arn            = aws_iam_role.task.arn

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "X86_64"
  }

  container_definitions = jsonencode([{
    name      = "ingest"
    image     = "${aws_ecr_repository.ingest.repository_url}:latest" # a push to main replaces "latest"
    essential = true
    environment = [
      { name = "DOCS_URI", value = "s3://${aws_s3_bucket.docs.bucket}" },
      { name = "AWS_DEFAULT_REGION", value = "us-east-2" },
    ]
    secrets = [{ name = "DATABASE_URL", valueFrom = local.database_url_arn }]
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        "awslogs-group"         = aws_cloudwatch_log_group.ingest.name
        "awslogs-region"        = "us-east-2"
        "awslogs-stream-prefix" = "ingest" # stream name: ingest/ingest/<task id>
      }
    }
  }])
}

locals {
  # Where a task runs: the public subnets with a public IP (reaches S3/ECR/SSM without a NAT gateway),
  # in the security group that the database lets in
  subnets = [data.aws_subnet.public_a.id, data.aws_subnet.public_b.id]
}

# ---------- Once a day at 03:00 Pacific ----------

resource "aws_iam_role" "scheduler" {
  name = "ai-assistant-ingest-scheduler"
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Principal = { Service = "scheduler.amazonaws.com" }, Action = "sts:AssumeRole" }]
  })
}

resource "aws_iam_role_policy" "scheduler" {
  role = aws_iam_role.scheduler.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Effect = "Allow", Action = "ecs:RunTask", Resource = "${aws_ecs_task_definition.ingest.arn_without_revision}:*" },
      { Effect = "Allow", Action = "iam:PassRole", Resource = [aws_iam_role.execution.arn, aws_iam_role.task.arn] },
    ]
  })
}

resource "aws_scheduler_schedule" "daily" {
  name                         = "ai-assistant-ingest-daily"
  schedule_expression          = "cron(0 3 * * ? *)"
  schedule_expression_timezone = "America/Los_Angeles"

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = aws_ecs_cluster.main.arn
    role_arn = aws_iam_role.scheduler.arn

    ecs_parameters {
      task_definition_arn = aws_ecs_task_definition.ingest.arn_without_revision # newest revision
      launch_type         = "FARGATE"

      network_configuration {
        subnets          = local.subnets
        security_groups  = [data.aws_security_group.ingest.id]
        assign_public_ip = true
      }
    }

    retry_policy {
      maximum_retry_attempts = 2
    }
  }
}

# ---------- "Run now" button: CodeBuild > ai-assistant-ingest-run > Start build ----------
# Starts the task, waits for it to stop, prints its log, and fails if ingest.py failed

resource "aws_iam_role" "run" {
  name = "ai-assistant-ingest-run"
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Principal = { Service = "codebuild.amazonaws.com" }, Action = "sts:AssumeRole" }]
  })
}

resource "aws_iam_role_policy" "run" {
  role = aws_iam_role.run.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Effect = "Allow", Action = ["logs:CreateLogGroup", "logs:CreateLogStream", "logs:PutLogEvents"], Resource = "*" },
      { Effect = "Allow", Action = "ecs:RunTask", Resource = "${aws_ecs_task_definition.ingest.arn_without_revision}:*" },
      { Effect = "Allow", Action = "ecs:DescribeTasks", Resource = "*" },
      { Effect = "Allow", Action = "iam:PassRole", Resource = [aws_iam_role.execution.arn, aws_iam_role.task.arn] },
      { Effect = "Allow", Action = "logs:GetLogEvents", Resource = "${aws_cloudwatch_log_group.ingest.arn}:*" },
    ]
  })
}

resource "aws_codebuild_project" "run" {
  name          = "ai-assistant-ingest-run"
  description   = "Run the ingestion once now: Start build, then read the result in the build log"
  service_role  = aws_iam_role.run.arn
  build_timeout = 60

  source {
    type      = "NO_SOURCE"
    buildspec = <<-EOT
      version: 0.2
      env:
        shell: bash
      phases:
        build:
          commands:
            - |
              set -euo pipefail
              TASK=$(aws ecs run-task --cluster "$CLUSTER" --task-definition "$TASK_FAMILY" --launch-type FARGATE \
                --network-configuration "awsvpcConfiguration={subnets=[$SUBNETS],securityGroups=[$SECURITY_GROUP],assignPublicIp=ENABLED}" \
                --query 'tasks[0].taskArn' --output text)
              echo "Started task $TASK"
              while true; do
                STATUS=$(aws ecs describe-tasks --cluster "$CLUSTER" --tasks "$TASK" --query 'tasks[0].lastStatus' --output text)
                echo "$(date +%T) $STATUS"
                [ "$STATUS" = "STOPPED" ] && break
                sleep 15
              done
              echo "----- ingest.py output -----"
              aws logs get-log-events --log-group-name "$LOG_GROUP" --log-stream-name "ingest/ingest/$${TASK##*/}" \
                --start-from-head --query 'events[].message' --output text | tr '\t' '\n' || echo "(no log)"
              echo "----------------------------"
              aws ecs describe-tasks --cluster "$CLUSTER" --tasks "$TASK" \
                --query 'tasks[0].{exitCode:containers[0].exitCode,stoppedReason:stoppedReason}'
              CODE=$(aws ecs describe-tasks --cluster "$CLUSTER" --tasks "$TASK" --query 'tasks[0].containers[0].exitCode' --output text)
              [ "$CODE" = "0" ]
    EOT
  }

  artifacts {
    type = "NO_ARTIFACTS"
  }

  environment {
    type         = "LINUX_CONTAINER"
    compute_type = "BUILD_GENERAL1_SMALL"
    image        = "aws/codebuild/standard:7.0"

    environment_variable {
      name  = "CLUSTER"
      value = aws_ecs_cluster.main.name
    }
    environment_variable {
      name  = "TASK_FAMILY"
      value = aws_ecs_task_definition.ingest.family
    }
    environment_variable {
      name  = "SUBNETS"
      value = join(",", local.subnets)
    }
    environment_variable {
      name  = "SECURITY_GROUP"
      value = data.aws_security_group.ingest.id
    }
    environment_variable {
      name  = "LOG_GROUP"
      value = aws_cloudwatch_log_group.ingest.name
    }
  }
}
