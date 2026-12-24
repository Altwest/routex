include $(TOPDIR)/rules.mk

PKG_NAME:=routex

ROUTEX_SOURCE_VERSION:=$(or $(ROUTEX_PACKAGE_VERSION),$(ROUTEX_VERSION))
ROUTEX_HAS_RELEASE_VERSION:=$(if $(filter dev,$(ROUTEX_SOURCE_VERSION)),,$(ROUTEX_SOURCE_VERSION))
ROUTEX_COMPILED_VERSION:=$(if $(ROUTEX_HAS_RELEASE_VERSION),$(ROUTEX_SOURCE_VERSION),$(or $(ROUTEX_SOURCE_VERSION),3.2.23))
ROUTEX_RELEASE_VERSION_VALID:=$(if $(ROUTEX_HAS_RELEASE_VERSION),$(shell printf '%s\n' '$(ROUTEX_SOURCE_VERSION)' | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$$' && printf '1'),1)

ifeq ($(ROUTEX_RELEASE_VERSION_VALID),)
$(error ROUTEX_PACKAGE_VERSION and ROUTEX_VERSION must use x.y.z format)
endif

PKG_VERSION:=$(or $(ROUTEX_HAS_RELEASE_VERSION),3.2.23)
PKG_RELEASE:=

PKG_MAINTAINER:=Altwest <altwest64@gmail.com>
PKG_LICENSE:=GPL-2.0-or-later

include $(INCLUDE_DIR)/package.mk

define Package/routex
	SECTION:=net
	CATEGORY:=Network
	DEPENDS:=+libc +ca-bundle +kmod-inet-diag +kmod-netlink-diag +kmod-tun +curl +ucode +ucode-mod-fs +ucode-mod-uci +kmod-nft-tproxy +coreutils-base64 +bind-dig +nftables +kmod-nft-nat +ip-full
	CONFLICTS:=https-dns-proxy nextdns luci-app-passwall luci-app-passwall2 forkop podkop-plus podkop trafira luci-app-trafira luci-app-trafira-warp luci-app-routex-warp
	USERID:=routexbyedpi:routexbyedpi
	TITLE:=RouteX backend service
	URL:=https://github.com/Altwest/routex
	PKGARCH:=all
endef

define Package/routex/description
	Rule-based RouteX backend with hybrid sing-box + zapret + ByeDPI orchestration for OpenWrt
endef

define Build/Configure
endef

define Build/Compile
endef

define Package/routex/postinst
#!/bin/sh
[ -s $${IPKG_INSTROOT}/lib/functions.sh ] || exit 0
. $${IPKG_INSTROOT}/lib/functions.sh
export root="$${IPKG_INSTROOT}"
export pkgname="routex"
add_group_and_user
if ! group_exists "routexbyedpi"; then
	_rx_gid="$$(group_add_next "routexbyedpi")"
else
	_rx_gid="$$(awk -F: '$$1 == "routexbyedpi" { print $$3; exit }' "$${IPKG_INSTROOT}/etc/group" 2>/dev/null)"
fi
if ! user_exists "routexbyedpi"; then
	user_add "routexbyedpi" "" "$${_rx_gid}"
fi
group_add_user "routexbyedpi" "routexbyedpi"
[ -n "$${IPKG_INSTROOT}" ] && exit 0
ROUTEX_LIB=/usr/lib/routex ucode -L /usr/lib/routex /usr/lib/routex/config/migration.uc migrate || exit $$?
/usr/bin/routex package_postinst
endef

define Package/routex/prerm
#!/usr/bin/ucode

let action = ARGV[0] == null ? "" : "" + ARGV[0];
if (action != "" && action != "remove" && action != "upgrade")
	exit(1);

if (getenv("IPKG_INSTROOT") == null || getenv("IPKG_INSTROOT") == "") {
	let q = (v) => "'" + replace("" + v, /'/g, "'\\''") + "'";
	let cmd = "/usr/bin/routex package_prerm";
	if (action != "")
		cmd += " " + q(action);
	system(cmd + " >/dev/null 2>&1");
}

exit(0);
endef

define Package/routex/postrm
#!/bin/sh
[ "$${1:-remove}" = "remove" ] || exit 0
for d in "$${IPKG_INSTROOT}/usr/lib/routex" "$${IPKG_INSTROOT}/usr/share/routex"; do
	[ -d "$$d" ] && find "$$d" -depth -type d -exec rmdir {} + 2>/dev/null || true
done
exit 0
endef

define Package/routex/conffiles
/etc/config/routex
endef

define Package/routex/install
	$(INSTALL_DIR) $(1)/etc/init.d
	$(INSTALL_BIN) ./files/etc/init.d/routex $(1)/etc/init.d/routex

	$(INSTALL_DIR) $(1)/etc/config
	$(INSTALL_CONF) ./files/etc/config/routex $(1)/etc/config/routex

	$(INSTALL_DIR) $(1)/usr/bin
	$(INSTALL_BIN) ./files/usr/bin/routex $(1)/usr/bin/routex
	$(INSTALL_BIN) ./files/usr/bin/routex-backup $(1)/usr/bin/routex-backup
	$(INSTALL_BIN) ./files/usr/bin/routex-config $(1)/usr/bin/routex-config
	$(INSTALL_BIN) ./files/usr/bin/routex-read $(1)/usr/bin/routex-read

	$(INSTALL_DIR) $(1)/usr/lib/routex
	$(CP) ./files/usr/lib/routex/. $(1)/usr/lib/routex/

	$(INSTALL_DIR) $(1)/usr/share/routex
	$(INSTALL_DATA) ./files/usr/share/routex/gaming-presets.json $(1)/usr/share/routex/gaming-presets.json
	$(INSTALL_DATA) ./files/usr/share/routex/service-check-profiles.json $(1)/usr/share/routex/service-check-profiles.json

	sed -i -e 's/env("ROUTEX_VERSION", "[^"]*")/env("ROUTEX_VERSION", "$(ROUTEX_COMPILED_VERSION)")/g' $(1)/usr/lib/routex/core/constants.uc
endef

$(eval $(call BuildPackage,routex))
