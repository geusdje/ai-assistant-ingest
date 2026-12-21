output "docs_bucket" {
  description = "Upload documents here (S3 console: open the bucket > Upload)"
  value       = aws_s3_bucket.docs.bucket
}

output "run_now" {
  description = "Run the ingestion once: CodeBuild > this project > Start build, then read the build log"
  value       = aws_codebuild_project.run.name
}

output "image_repository" {
  value = aws_ecr_repository.ingest.repository_url
}
