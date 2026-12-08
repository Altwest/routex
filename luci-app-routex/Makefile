include $(TOPDIR)/rules.mk

PKG_NAME:=luci-app-routex

ROUTEX_SOURCE_VERSION:=$(or $(ROUTEX_PACKAGE_VERSION),$(ROUTEX_VERSION))
ROUTEX_HAS_RELEASE_VERSION:=$(if $(filter dev,$(ROUTEX_SOURCE_VERSION)),,$(ROUTEX_SOURCE_VERSION))
ROUTEX_COMPILED_VERSION:=$(if $(ROUTEX_HAS_RELEASE_VERSION),$(ROUTEX_SOURCE_VERSION),$(or $(ROUTEX_SOURCE_VERSION),3.2.10))
ROUTEX_RELEASE_VERSION_VALID:=$(if $(ROUTEX_HAS_RELEASE_VERSION),$(shell printf '%s\n' '$(ROUTEX_SOURCE_VERSION)' | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$$' && printf '1'),1)

ifeq ($(ROUTEX_RELEASE_VERSION_VALID),)
$(error ROUTEX_PACKAGE_VERSION and ROUTEX_VERSION must use x.y.z format)
endif

PKG_VERSION:=$(or $(ROUTEX_HAS_RELEASE_VERSION),3.2.10)
PKG_RELEASE:=
PKG_PO_VERSION:=$(PKG_VERSION)

LUCI_TITLE:=Rule-based RouteX LuCI app with hybrid sing-box + zapret orchestration
LUCI_DEPENDS:=+luci-base +routex
LUCI_PKGARCH:=all
LUCI_LANG.ru:=Русский (Russian)
LUCI_LANG.en:=English
LUCI_MAINTAINER:=Altwest <altwest64@gmail.com>
LUCI_DESCRIPTION:=Rule-based RouteX LuCI app with hybrid sing-box + zapret orchestration
LUCI_MINIFY_JS:=0

PKG_LICENSE:=GPL-2.0-or-later
LUCI_LANGUAGES:=en ru

define Build/Prepare/$(PKG_NAME)
	sed -i -e 's/var \$="routex",ns="[^"]*"/var \$="routex",ns="$(ROUTEX_COMPILED_VERSION)"/g' $(PKG_BUILD_DIR)/htdocs/luci-static/resources/view/routex/main.js
endef

include $(TOPDIR)/feeds/luci/luci.mk

# call BuildPackage - OpenWrt buildroot signature
