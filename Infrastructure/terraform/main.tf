terraform {
  required_version = ">= 1.5"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~>4.0"
    }
  }

  backend "azurerm" {
    resource_group_name  = "rg-tfstate"
    storage_account_name = "supervisiontfstated"
    container_name       = "tfstate"
    key                  = "supervision-dev.terraform.tfstate"
  }
}

provider "azurerm" {
  features {}
}

resource "azurerm_resource_group" "main" {
  name     = var.resource_group_name
  location = var.location
  tags     = var.common_tags
}

resource "azurerm_container_registry" "acr" {
  name                = var.acr_name
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location
  sku                 = "Basic"
  admin_enabled       = false
  tags                = var.common_tags
}

resource "azurerm_kubernetes_cluster" "aks" {
  name                = var.aks_name
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  dns_prefix          = var.dns_prefix
  kubernetes_version  = var.kubernetes_version

  sku_tier = "Free"

  node_provisioning_profile {
    mode               = "Manual"
    default_node_pools = "Auto"
  }

  default_node_pool {
    name       = "fixedpool"
    node_count = var.fixed_node_count
    vm_size    = var.fixed_vm_size
    # Label cho fixed pool: chứa monitoring stack + job/application service
    node_labels = {
      "nodepool" = "fixed"
    }

    upgrade_settings {
      drain_timeout_in_minutes      = 30
      max_surge                     = "10%"
      node_soak_duration_in_minutes = 5
    }
  }

  identity {
    type = "SystemAssigned"
  }

  # Azure CNI: bắt buộc để NetworkPolicy hoạt động đúng trên AKS
  network_profile {
    network_plugin    = "azure"
    network_policy    = "azure"
    load_balancer_sku = "standard"
  }

  tags = var.common_tags
}

resource "azurerm_role_assignment" "acr_pull" {

  scope = azurerm_container_registry.acr.id

  role_definition_name = "AcrPull"

  principal_id = azurerm_kubernetes_cluster.aks.kubelet_identity[0].object_id
}

resource "azurerm_kubernetes_cluster_node_pool" "scalable" {
  name                  = "scalepool"
  kubernetes_cluster_id = azurerm_kubernetes_cluster.aks.id
  vm_size               = var.scalable_vm_size
  auto_scaling_enabled  = true
  min_count             = var.scalable_min_count
  max_count             = var.scalable_max_count
  mode                  = "User"
  # Label cho scale pool: chứa các service VIP (api-gateway, user, recommend)
  node_labels = {
    "nodepool" = "scale"
  }

  upgrade_settings {
    drain_timeout_in_minutes      = 30
    max_surge                     = "10%"
    node_soak_duration_in_minutes = 5
  }
}