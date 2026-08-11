###############################################################################
# Bootstrap — run this ONCE, manually, before the main Terraform config or
# the CI/CD pipeline ever runs.
#
# This solves a real chicken-and-egg problem: Terraform's `azurerm` backend
# stores state *in* a Storage Account, but Terraform can't create the place
# it stores its own state before that place exists. Every real Terraform-on-
# Azure setup needs some minimum of infrastructure created outside the main
# managed configuration — this is that minimum, kept deliberately tiny:
# just a resource group + storage account + blob container for state.
#
# This has its own *local* state (or none at all — see README, plain
# `terraform apply` with local state is fine here since you'll run this
# maybe once per environment, by hand). Do not point this at the same
# backend it creates.
###############################################################################

terraform {
  required_version = ">= 1.5.0"
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 3.100"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }
  # No backend block — intentionally local state for this one-time step.
}

provider "azurerm" {
  features {}
}

variable "prefix" {
  type    = string
  default = "filedemo"
}

variable "location" {
  type    = string
  default = "eastus"
}

resource "random_id" "suffix" {
  byte_length = 3
}

resource "azurerm_resource_group" "state" {
  name     = "rg-${var.prefix}-tfstate"
  location = var.location
}

resource "azurerm_storage_account" "state" {
  name                     = substr("sttfstate${var.prefix}${random_id.suffix.hex}", 0, 24)
  resource_group_name      = azurerm_resource_group.state.name
  location                 = azurerm_resource_group.state.location
  account_tier             = "Standard"
  account_replication_type = "LRS"

  blob_properties {
    versioning_enabled = true # cheap insurance against a bad apply corrupting state
  }
}

resource "azurerm_storage_container" "tfstate" {
  name                  = "tfstate"
  storage_account_name  = azurerm_storage_account.state.name
  container_access_type = "private"
}

output "backend_config" {
  description = "Paste these values into terraform/backend.hcl, or pass as -backend-config flags"
  value = {
    resource_group_name  = azurerm_resource_group.state.name
    storage_account_name = azurerm_storage_account.state.name
    container_name       = azurerm_storage_container.tfstate.name
    key                  = "azure-demo-app.tfstate"
  }
}
