terraform {
  required_version = ">= 1.11.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  # Bootstrap deliberately uses local state: it creates the bucket that every other
  # stack uses as a backend, so it cannot depend on that bucket. The state file is
  # gitignored and must be backed up out of band. There is no locking with local state.
}
