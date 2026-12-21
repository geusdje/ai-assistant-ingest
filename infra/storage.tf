# ---------- Documents: upload files here (folders become the "domain" of their chunks) ----------

resource "aws_s3_bucket" "docs" {
  bucket = "ai-assistant-docs-665651551684"
  # No force_destroy: destroy stops if documents are still in the bucket, so they can't be lost by accident
}

resource "aws_s3_bucket_versioning" "docs" {
  bucket = aws_s3_bucket.docs.id
  versioning_configuration {
    status = "Enabled" # an overwritten or deleted document can be restored
  }
}

resource "aws_s3_bucket_public_access_block" "docs" {
  bucket                  = aws_s3_bucket.docs.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# ---------- Image registry ----------

resource "aws_ecr_repository" "ingest" {
  name         = "ai-assistant-ingest" # must match ECR_REPO in buildspec.yml
  force_delete = true
}

# The image is ~5 GB (the model is inside), so keep only the last 2
resource "aws_ecr_lifecycle_policy" "ingest" {
  repository = aws_ecr_repository.ingest.name
  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "Keep the last 2 images"
      selection    = { tagStatus = "any", countType = "imageCountMoreThan", countNumber = 2 }
      action       = { type = "expire" }
    }]
  })
}
