output "cluster_name" {
  value = aws_eks_cluster.lab.name
}

output "region" {
  value = var.region
}

output "bucket" {
  value = aws_s3_bucket.data.id
}

output "reader_role_arn" {
  value = aws_iam_role.reader.arn
}

output "namespace" {
  value = local.namespace
}
