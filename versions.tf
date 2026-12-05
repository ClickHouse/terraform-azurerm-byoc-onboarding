terraform {
  required_version = ">=1.3"

  required_providers {
    azuread = {
      source  = "hashicorp/azuread"
      version = ">=2.44"
    }
    azurerm = {
      source  = "hashicorp/azurerm"
      version = ">=3.0"
    }
  }
}
