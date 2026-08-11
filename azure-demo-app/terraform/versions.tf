###############################################################################
# Provider and backend configuration.
#
# The backend block below is intentionally left as a partial configuration
# (no values) — the actual storage account/container/key are supplied at
# `terraform init` time via -backend-config, either on the command line or
# from backend.hcl (see README.md and terraform/bootstrap/ for how that
# storage account gets created in the first place — Terraform can't create
# the place it stores its own state before it exists).
###############################################################################

terraform {
  required_version = ">= 1.5.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 3.100"
    }
    azuread = {
      source  = "hashicorp/azuread"
      version = "~> 2.47"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
    azapi = {
      source  = "azure/azapi"
      version = "~> 1.13"
    }
  }

  backend "azurerm" {
    # Supplied via -backend-config at `terraform init` time:
    #   resource_group_name  = "<state-rg>"
    #   storage_account_name = "<state-storage-account>"
    #   container_name       = "tfstate"
    #   key                  = "azure-demo-app.tfstate"
  }
}

provider "azurerm" {
  features {
    key_vault {
      # Keeps `terraform destroy` from leaving the vault in a soft-deleted
      # state that blocks reusing the same name on the very next apply,
      # matching this project's "destroy is really destroy" philosophy from
      # deploy.sh. Remove this for anything you actually want recoverable.
      purge_soft_delete_on_destroy    = true
      recover_soft_deleted_key_vaults = true
    }
    resource_group {
      prevent_deletion_if_contains_resources = false
    }
  }
}

provider "azuread" {}

data "azurerm_client_config" "current" {}
