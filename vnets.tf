# This terraform plan defines the resources necessary to provision the Virtual
# Networks in Azure according to IEP-002:
#   <https://github.com/jenkins-infra/iep/tree/master/iep-002>
#
#                                                  ┌────────────────┐   Vnet peering
#                                                  │     Public     │◄───────────────────┐
#                                                  │    Sponsored   │              ┌─────▼──────────────┐
#                                                  │     VNet       │              │                    │
#                                                  │                │              │                    │
#                                                  │   IPv4 + IPv6  │              │   Public DB VNet   │
#                                                  └────────────────┘            ┌►│                    │
#                                                    │          │                │ │                    │
#                                                    │          │                │ └───────────▲────────┘
#  The Internet ─────────────────────────────────────┘    VNet peering           │             │
#                                                               │                │             │
#      │                                                        │                │             │
#      │                                           ┌────────────▼───┐            │             │
#      │         ┌───────────────────────┐         │                │◄───────────┘             │
#      │         │                       │         │                │ Vnet peering             │
#      └─────────►  Private VPN Gateway  ◄─────────►  Private VNet  │                          │
#                │                       │         │                │                          │
#                └───────────────────────┘ ┌──────►│                │       ┌──────────────────▼─────┐
#                                          │       └─▲─────▲───▲──▲─┘       │                        │
#                                          │         │     │   │  │         │ InfraCI-sponsored VNet │
#                                          │         │     │   VNet─Peerings►                        │
#                                   VNet Peering     │     │   │            └───────────────────────▲┘
#                                          │         │     │   │  ┌─────────────────────────────┐   │
#                                          │         │     │   │  │                             │   │
#                                          │       VNet Peerings──►  Privatek8s-sponsored Vnet  │   │
#                                          │         │            │                             │◄──┘
#                                          ▼         │            └─────────────────────────────┘
#                     ┌────────────────────────┐     │
#                     │                        │     │
#                     │ Trusted-sponsored VNet │     │
#                     │                        │     │
#                     └────────────────────────┘     │
#                                                    │
#                                           ┌────────▼───────────────┐
#                                           │                        │
#                                           │  CertCi-sponsored Vnet │
#                                           │                        │
#                                           └────────────────────────┘
#
# See also https://github.com/jenkins-infra/azure/blob/legacy-tf/plans/vnets.tf

module "public_sponsored_vnet" {
  source = "./modules/azure-full-vnet"

  providers = {
    azurerm = azurerm.jenkins-sponsored
  }

  base_name = "public-sponsored"
  tags      = local.default_tags
  location  = var.location
  # No NAT gateway as the AKS cluster requires an LB for its outbound method (due to IPv6 unsupported on NAT gateways)
  vnet_address_space = ["10.7.0.0/21", "fd00:db8:7eca::/48"] # 10.7.0.0 - 10.7.7.255, fd00:0db8:7eca:0000:0000:0000:0000:0000 - fd00:0db8:7eca:ffff:ffff:ffff:ffff:ffff
  subnets = [
    {
      # publick8s_sponsored AKS cluster with Azure CNI and dual-stack
      name = "publick8s-sponsored"
      address_prefixes = [
        "10.7.0.0/24",             # 10.7.0.0 - 10.7.0.255
        "fd00:db8:7eca:7eee::/64", # fd00:0db8:7eca:7eee:0000:0000:0000:0000 - fd00:0db8:7eca:7eee:ffff:ffff:ffff:ffff
      ]
      service_endpoints                             = ["Microsoft.Storage"]
      delegations                                   = {}
      private_link_service_network_policies_enabled = false # Required to define Azure PLS
      private_endpoint_network_policies             = "Enabled"
    },
  ]

  peered_vnets = {
    "${module.private_vnet.vnet_name}"                       = module.private_vnet.vnet_id,
    "${module.public_db_vnet.vnet_name}"                     = module.public_db_vnet.vnet_id,
    "${module.infra_ci_jenkins_io_sponsored_vnet.vnet_name}" = module.infra_ci_jenkins_io_sponsored_vnet.vnet_id,
  }
}

module "private_vnet" {
  source = "./modules/azure-full-vnet"

  base_name         = "private"
  tags              = local.default_tags
  location          = var.location
  gateway_name      = "private-outbound"
  outbound_ip_count = 2
  gateway_subnets_exclude = [
    "private-vnet-dmz", # Outbound method for the VPN VM should use its public IP
  ]
  vnet_address_space = ["10.248.0.0/14"] # 10.248.0.1 - 10.251.255.254
  subnets = [
    {
      # Dedicated subnet for external access (such as VPN external NIC)
      name                                          = "private-vnet-dmz"
      address_prefixes                              = ["10.248.0.0/28"]
      service_endpoints                             = []
      delegations                                   = {}
      private_link_service_network_policies_enabled = true
      private_endpoint_network_policies             = "Enabled"
    },
    {
      # Dedicated subnet for machine to machine private communications
      name                                          = "private-vnet-data-tier"
      address_prefixes                              = ["10.248.1.0/24"] # 10.248.1.0 - 10.248.1.255
      service_endpoints                             = []
      delegations                                   = {}
      private_link_service_network_policies_enabled = true
      private_endpoint_network_policies             = "Enabled"
    },
  ]

  peered_vnets = {
    "${module.public_sponsored_vnet.vnet_name}"                = module.public_sponsored_vnet.vnet_id,
    "${module.public_db_vnet.vnet_name}"                       = module.public_db_vnet.vnet_id,
    "${module.infra_ci_jenkins_io_sponsored_vnet.vnet_name}"   = module.infra_ci_jenkins_io_sponsored_vnet.vnet_id,
    "${module.cert_ci_jenkins_io_sponsored_vnet.vnet_name}"    = module.cert_ci_jenkins_io_sponsored_vnet.vnet_id,
    "${module.release_ci_jenkins_io_sponsored_vnet.vnet_name}" = module.release_ci_jenkins_io_sponsored_vnet.vnet_id,
    "${module.trusted_ci_jenkins_io_sponsored_vnet.vnet_name}" = module.trusted_ci_jenkins_io_sponsored_vnet.vnet_id,
    "${module.privatek8s_sponsored_vnet.vnet_name}"            = module.privatek8s_sponsored_vnet.vnet_id,
  }
}

module "trusted_ci_jenkins_io_sponsored_vnet" {
  source = "./modules/azure-full-vnet"

  providers = {
    azurerm = azurerm.jenkins-sponsored
  }

  base_name          = "trusted-ci-jenkins-io-sponsored"
  gateway_name       = "trusted-outbound"
  tags               = local.default_tags
  location           = var.location
  vnet_address_space = ["10.252.16.0/22"] # 10.252.16.0 - 10.252.19.255
  set_default_nsg    = true
  subnets = [
    {
      name                                          = "trusted-ci-jenkins-io-sponsored-vnet-ephemeral-agents"
      address_prefixes                              = ["10.252.16.0/24"] # 10.252.16.0 - 10.252.16.255
      service_endpoints                             = ["Microsoft.Storage"]
      delegations                                   = {}
      private_link_service_network_policies_enabled = true
      private_endpoint_network_policies             = "Enabled"
    },
    {
      name                                          = "trusted-ci-jenkins-io-sponsored-vnet-permanent-agents"
      address_prefixes                              = ["10.252.17.0/24"] # 10.252.17.0 - 10.252.17.255
      service_endpoints                             = ["Microsoft.Storage"]
      delegations                                   = {}
      private_link_service_network_policies_enabled = true
      private_endpoint_network_policies             = "Disabled"
    },
    {
      name                                          = "trusted-ci-jenkins-io-sponsored-vnet-commons"
      address_prefixes                              = ["10.252.18.0/24"] # 10.252.18.0 - 10.252.18.255
      service_endpoints                             = ["Microsoft.Storage"]
      delegations                                   = {}
      private_link_service_network_policies_enabled = true
      private_endpoint_network_policies             = "Disabled"
    },
    {
      name                                          = "trusted-ci-jenkins-io-sponsored-vnet-controller"
      address_prefixes                              = ["10.252.19.0/24"] # 10.252.19.0 - 10.252.19.255
      service_endpoints                             = ["Microsoft.Storage"]
      delegations                                   = {}
      private_link_service_network_policies_enabled = true
      private_endpoint_network_policies             = "Disabled"
    },
  ]

  peered_vnets = {
    "${module.private_vnet.vnet_name}" = module.private_vnet.vnet_id,
  }
}

module "cert_ci_jenkins_io_sponsored_vnet" {
  source = "./modules/azure-full-vnet"

  providers = {
    azurerm = azurerm.jenkins-sponsored
  }

  base_name          = "cert-ci-jenkins-io-sponsored"
  gateway_name       = "cert-ci-jenkins-io-outbound-sponsored"
  outbound_ip_count  = 2
  tags               = local.default_tags
  location           = "Sweden Central"
  vnet_address_space = ["10.205.0.0/22"] # 10.205.0.1 - 10.205.3.254

  set_default_nsg = true

  subnets = [
    {
      name             = "cert-ci-jenkins-io-sponsored-vnet-ephemeral-agents"
      address_prefixes = ["10.205.0.0/24"] # 10.205.0.1 - 10.205.0.254
      service_endpoints = [
        "Microsoft.Storage.Global", # Allow storage access from other regions (since this network is in Sweden)
      ]
      delegations                                   = {}
      private_link_service_network_policies_enabled = true
      private_endpoint_network_policies             = "Enabled"
    },
    {
      name             = "cert-ci-jenkins-io-sponsored-vnet-commons"
      address_prefixes = ["10.205.1.0/24"] # 10.205.1.1 - 10.205.1.254
      service_endpoints = [
        "Microsoft.Storage.Global", # Allow storage access from other regions (since this network is in Sweden)
      ]
      delegations                                   = {}
      private_link_service_network_policies_enabled = true
      private_endpoint_network_policies             = "Enabled"
    },
    {
      name             = "cert-ci-jenkins-io-sponsored-vnet-controller"
      address_prefixes = ["10.205.2.0/24"] # 10.205.2.1 - 10.205.2.254
      service_endpoints = [
        "Microsoft.Storage.Global", # Allow storage access from other regions (since this network is in Sweden)
      ]
      delegations                                   = {}
      private_link_service_network_policies_enabled = true
      private_endpoint_network_policies             = "Enabled"
    },
  ]

  peered_vnets = {
    "${module.private_vnet.vnet_name}" = module.private_vnet.vnet_id,
  }
}

module "infra_ci_jenkins_io_sponsored_vnet" {
  source = "./modules/azure-full-vnet"

  providers = {
    azurerm = azurerm.jenkins-sponsored
  }

  base_name          = "infra-ci-jenkins-io-sponsored"
  gateway_name       = "infra-ci-jenkins-io-outbound-sponsored"
  outbound_ip_count  = 2
  tags               = local.default_tags
  location           = var.location
  vnet_address_space = ["10.5.4.0/22"] # 10.5.4.1 - 10.5.7.254

  subnets = [
    {
      name                                          = "infra-ci-jenkins-io-sponsored-vnet-ephemeral-agents"
      address_prefixes                              = ["10.5.4.0/24"] # 10.5.4.1 - 10.5.4.254
      service_endpoints                             = ["Microsoft.KeyVault", "Microsoft.Storage"]
      delegations                                   = {}
      private_link_service_network_policies_enabled = true
      private_endpoint_network_policies             = "Enabled"
    },
    {
      name                                          = "infra-ci-jenkins-io-sponsored-vnet-packer-builds"
      address_prefixes                              = ["10.5.5.0/24"] # 10.5.5.1 - 10.5.5.254
      service_endpoints                             = ["Microsoft.KeyVault", "Microsoft.Storage"]
      delegations                                   = {}
      private_link_service_network_policies_enabled = true
      private_endpoint_network_policies             = "Enabled"
    },
    {
      name                                          = "infra-ci-jenkins-io-sponsored-vnet-kubernetes-agents"
      address_prefixes                              = ["10.5.6.0/24"] # 10.5.6.0 - 10.5.6.254
      service_endpoints                             = ["Microsoft.KeyVault", "Microsoft.Storage"]
      delegations                                   = {}
      private_link_service_network_policies_enabled = true
      private_endpoint_network_policies             = "Enabled"
    },
    # Unused for now, could be used for a VM for the controller
    {
      name                                          = "infra-ci-jenkins-io-sponsored-vnet-controller"
      address_prefixes                              = ["10.5.7.0/27"] # 10.5.7.0 - 10.5.7.31
      service_endpoints                             = ["Microsoft.KeyVault", "Microsoft.Storage"]
      delegations                                   = {}
      private_link_service_network_policies_enabled = true
      private_endpoint_network_policies             = "Enabled"
    },
    {
      name                                          = "infra-ci-jenkins-io-sponsored-vnet-commons"
      address_prefixes                              = ["10.5.7.32/27"] # 10.5.7.32 - 10.5.7.63
      service_endpoints                             = ["Microsoft.KeyVault", "Microsoft.Storage"]
      delegations                                   = {}
      private_link_service_network_policies_enabled = true
      private_endpoint_network_policies             = "Enabled"
    },
  ]

  peered_vnets = {
    "${module.private_vnet.vnet_name}"              = module.private_vnet.vnet_id,
    "${module.public_db_vnet.vnet_name}"            = module.public_db_vnet.vnet_id,
    "${module.public_sponsored_vnet.vnet_name}"     = module.public_sponsored_vnet.vnet_id,
    "${module.privatek8s_sponsored_vnet.vnet_name}" = module.privatek8s_sponsored_vnet.vnet_id,
  }
}

module "release_ci_jenkins_io_sponsored_vnet" {
  source = "./modules/azure-full-vnet"

  providers = {
    azurerm = azurerm.jenkins-sponsored
  }

  base_name          = "release-ci-jenkins-io-sponsored"
  gateway_name       = "release-ci-jenkins-io-outbound-sponsored"
  outbound_ip_count  = 2
  tags               = local.default_tags
  location           = var.location
  vnet_address_space = ["10.5.8.0/22"] # 10.5.8.0 - 10.5.11.255
  set_default_nsg    = true

  subnets = [
    {
      name                                          = "release-ci-jenkins-io-sponsored-vnet-ephemeral-agents"
      address_prefixes                              = ["10.5.8.0/24"] # 10.5.8.1 - 10.5.8.254
      service_endpoints                             = ["Microsoft.KeyVault", "Microsoft.Storage"]
      delegations                                   = {}
      private_link_service_network_policies_enabled = true
      private_endpoint_network_policies             = "Enabled"
    },
    {
      name                                          = "release-ci-jenkins-io-sponsored-vnet-commons"
      address_prefixes                              = ["10.5.9.0/24"] # 10.5.8.1 - 10.5.8.254
      service_endpoints                             = ["Microsoft.KeyVault", "Microsoft.Storage"]
      delegations                                   = {}
      private_link_service_network_policies_enabled = true
      private_endpoint_network_policies             = "Enabled"
    },
  ]

  peered_vnets = {
    "${module.private_vnet.vnet_name}"              = module.private_vnet.vnet_id,
    "${module.privatek8s_sponsored_vnet.vnet_name}" = module.privatek8s_sponsored_vnet.vnet_id,
  }
}

module "privatek8s_sponsored_vnet" {
  source = "./modules/azure-full-vnet"

  providers = {
    azurerm = azurerm.jenkins-sponsored
  }

  base_name          = "privatek8s-sponsored"
  tags               = local.default_tags
  location           = var.location
  gateway_name       = "privatek8s-outbound-sponsored"
  outbound_ip_count  = 2
  vnet_address_space = ["10.6.0.0/21"] # 10.6.0.0 - 10.6.7.255
  subnets = [
    {
      name                                          = "privatek8s-sponsored-commons"
      address_prefixes                              = ["10.6.0.0/24"] # 10.6.0.0 - 10.6.0.255
      service_endpoints                             = []              # No service endpoint required: only Private Endpoints/ LBs are expected in this network
      delegations                                   = {}
      private_link_service_network_policies_enabled = true
      private_endpoint_network_policies             = "Enabled"
    },
    {
      name                                          = "privatek8s-sponsored-app"
      address_prefixes                              = ["10.6.1.0/24"] # 10.6.1.0 - 10.6.1.255
      service_endpoints                             = ["Microsoft.KeyVault", "Microsoft.Storage"]
      delegations                                   = {}
      private_link_service_network_policies_enabled = true
      private_endpoint_network_policies             = "Enabled"
    },
    {
      name                                          = "privatek8s-sponsored-release-ci-jenkins-io-controller"
      address_prefixes                              = ["10.6.2.0/24"] # 10.6.2.0 - 10.6.2.255
      service_endpoints                             = ["Microsoft.KeyVault", "Microsoft.Storage"]
      delegations                                   = {}
      private_link_service_network_policies_enabled = true
      private_endpoint_network_policies             = "Enabled"
    },
    {
      name                                          = "privatek8s-sponsored-release-ci-jenkins-io-agents"
      address_prefixes                              = ["10.6.3.0/24"] # 10.6.3.0 - 10.6.3.255
      service_endpoints                             = ["Microsoft.KeyVault", "Microsoft.Storage"]
      delegations                                   = {}
      private_link_service_network_policies_enabled = true
      private_endpoint_network_policies             = "Enabled"
    },
    {
      name                                          = "privatek8s-sponsored-infra-ci-jenkins-io-controller"
      address_prefixes                              = ["10.6.4.0/24"] # 10.6.4.0 - 10.6.4.255
      service_endpoints                             = ["Microsoft.KeyVault", "Microsoft.Storage"]
      delegations                                   = {}
      private_link_service_network_policies_enabled = true
      private_endpoint_network_policies             = "Enabled"
    }
  ]

  peered_vnets = {
    "${module.private_vnet.vnet_name}"                         = module.private_vnet.vnet_id,
    "${module.infra_ci_jenkins_io_sponsored_vnet.vnet_name}"   = module.infra_ci_jenkins_io_sponsored_vnet.vnet_id,
    "${module.release_ci_jenkins_io_sponsored_vnet.vnet_name}" = module.release_ci_jenkins_io_sponsored_vnet.vnet_id,
  }
}

# The DB are in this resource group due to legacy reasons. Moving RG would be risky. So we specify it here.
resource "azurerm_resource_group" "public" {
  name     = "public"
  location = var.location
  tags     = local.default_tags
}
moved {
  from = module.public_vnet.azurerm_resource_group.vnet_rg[0]
  to   = azurerm_resource_group.public
}
# separate vNET as Postgres/Mysql flexible server currently doesn't support a vNET with ipv4 and ipv6 address spaces
module "public_db_vnet" {
  source = "./modules/azure-full-vnet"

  base_name          = azurerm_resource_group.public.name
  use_existing_rg    = true
  custom_vnet_name   = "public-db-vnet"
  tags               = local.default_tags
  location           = var.location
  vnet_address_space = ["10.253.0.0/21"] # 10.253.0.1 - 10.253.7.254
  subnets = [
    # This subnet is reserved as "delegated" for the pgsql server on the public-db network
    # Ref. https://docs.microsoft.com/en-us/azure/postgresql/flexible-server/concepts-networking
    {
      name                                          = "public-db-vnet-postgres-tier",
      address_prefixes                              = ["10.253.0.0/24"], # 10.253.0.1 - 10.253.0.254,
      service_endpoints                             = [],
      private_link_service_network_policies_enabled = true
      private_endpoint_network_policies             = "Enabled"
      delegations = {
        "pgsql" = {
          service_delegations = [{
            name = "Microsoft.DBforPostgreSQL/flexibleServers"
            actions = [
              "Microsoft.Network/virtualNetworks/subnets/join/action",
            ]
          }]
        }
      }
    },
    # This subnet is reserved as "delegated" for the mysql server on the public-db network
    # Ref. https://docs.microsoft.com/en-us/azure/mysql/flexible-server/concepts-networking
    {
      name                                          = "public-db-vnet-mysql-tier",
      address_prefixes                              = ["10.253.1.0/24"] # 10.253.1.1 - 10.253.1.254
      service_endpoints                             = [],
      private_link_service_network_policies_enabled = true
      private_endpoint_network_policies             = "Enabled",
      delegations = {
        "mysql" = {
          service_delegations = [{
            name = "Microsoft.DBforMySQL/flexibleServers"
            actions = [
              "Microsoft.Network/virtualNetworks/subnets/join/action",
            ]
          }]
        }
      }
    }
  ]
  peered_vnets = {
    "${module.infra_ci_jenkins_io_sponsored_vnet.vnet_name}" = module.infra_ci_jenkins_io_sponsored_vnet.vnet_id,
    "${module.public_sponsored_vnet.vnet_name}"              = module.public_sponsored_vnet.vnet_id,
    "${module.private_vnet.vnet_name}"                       = module.private_vnet.vnet_id
  }
}
