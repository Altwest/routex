#!/usr/bin/env ucode
// RouteX Smart DPI Lab — Strategy Intelligence, Candidate Catalog, Scoring, Confidence & Smart Recommendations

let common = require("dpi_lab.common");

const OUTDATED_AGE_SEC = 86400 * 3; // 3 days
const MIN_IMPROVEMENT_DELTA = 5;    // Do not auto-replace current strategy for <5 pt gain

// Approved Zapret (nfqws) candidate catalog
const ZAPRET_CANDIDATES = [
	{
		id: "z1_multidisorder_badsum",
		component: "zapret",
		name: "Multidisorder + Badsum (Default)",
		version: "1.0",
		source: "approved_catalog",
		priority: 1,
		opt: "--filter-tcp=443 --dpi-desync=fake,multidisorder --dpi-desync-split-pos=1,midsld --dpi-desync-repeats=11 --dpi-desync-fooling=badsum --dpi-desync-fake-tls-mod=rnd,dupsid,sni=www.google.com"
	},
	{
		id: "z1_fakedsplit_autottl",
		component: "zapret",
		name: "Fakedsplit + AutoTTL",
		version: "1.0",
		source: "approved_catalog",
		priority: 2,
		opt: "--filter-tcp=443 --dpi-desync=fake,fakedsplit --dpi-desync-autottl=2 --dpi-desync-repeats=6 --dpi-desync-fooling=badsum,md5sig --dpi-desync-split-pos=1,midsld"
	},
	{
		id: "z1_multisplit_sniext",
		component: "zapret",
		name: "Multisplit SNIext + Host",
		version: "1.0",
		source: "approved_catalog",
		priority: 3,
		opt: "--filter-tcp=443 --dpi-desync=multisplit --dpi-desync-split-pos=1,sniext+1,host+1,midsld-2,midsld,midsld+2,endhost-1"
	},
	{
		id: "z1_fake_disorder2_badseq",
		component: "zapret",
		name: "Fake + Disorder2 (Badseq)",
		version: "1.0",
		source: "approved_catalog",
		priority: 4,
		opt: "--filter-tcp=443 --dpi-desync=fake,disorder2 --dpi-desync-repeats=8 --dpi-desync-fooling=badseq --dpi-desync-split-pos=midsld"
	},
	{
		id: "z1_syndata_multidisorder",
		component: "zapret",
		name: "Syndata + Multidisorder",
		version: "1.0",
		source: "approved_catalog",
		priority: 5,
		opt: "--filter-tcp=443 --dpi-desync=syndata,multidisorder --dpi-desync-split-pos=1,midsld --dpi-desync-fooling=badsum"
	},
	{
		id: "zm_v3_hostfakesplit_ozon",
		component: "zapret",
		name: "ZM v3: Hostfakesplit (ozon.ru, ts/md5sig)",
		version: "1.0",
		source: "zapret_manager",
		priority: 2,
		opt: "--filter-tcp=443 --dpi-desync=hostfakesplit --dpi-desync-hostfakesplit-mod=host=ozon.ru --dpi-desync-repeats=4 --dpi-desync-fooling=ts,md5sig --dpi-desync-badseq-increment=0"
	},
	{
		id: "zm_v6_hostfakesplit_2gis",
		component: "zapret",
		name: "ZM v6: Hostfakesplit (2gis, seqovl 726)",
		version: "1.0",
		source: "zapret_manager",
		priority: 3,
		opt: "--filter-tcp=443 --dpi-desync=hostfakesplit --dpi-desync-hostfakesplit-mod=host=i2.photo.2gis.com --dpi-desync-hostfakesplit-midhost=host-2 --dpi-desync-split-seqovl=726 --dpi-desync-fooling=badsum,badseq --dpi-desync-badseq-increment=0"
	},
	{
		id: "zm_v9_hostfakesplit_badseq",
		component: "zapret",
		name: "ZM v9: Hostfakesplit (ozon.ru, badseq/badsum)",
		version: "1.0",
		source: "zapret_manager",
		priority: 2,
		opt: "--filter-tcp=443 --dpi-desync=hostfakesplit --dpi-desync-fooling=badseq,badsum --dpi-desync-hostfakesplit-mod=host=ozon.ru --dpi-desync-badseq-increment=0"
	},
	{
		id: "zm_yv02_youtube_multisplit",
		component: "zapret",
		name: "ZM Yv02: YouTube Multisplit (sniext+1, seqovl 1)",
		version: "1.0",
		source: "zapret_manager",
		priority: 1,
		opt: "--filter-tcp=443 --dpi-desync=multisplit --dpi-desync-split-pos=1,sniext+1 --dpi-desync-split-seqovl=1"
	},
	{
		id: "z1_flowseal_fakedsplit_altorder1",
		component: "zapret",
		name: "Flowseal ALT1: Fakedsplit (altorder=1, badseq/badsum)",
		version: "1.0",
		source: "flowseal_community",
		priority: 2,
		opt: "--filter-tcp=443 --dpi-desync=fakedsplit --dpi-desync-split-pos=1,midsld --dpi-desync-fakedsplit-mod=altorder=1 --dpi-desync-fooling=badseq,badsum"
	},
	{
		id: "z1_flowseal_fakedsplit_altorder2",
		component: "zapret",
		name: "Flowseal ALT2: Fakedsplit (altorder=2, ts)",
		version: "1.0",
		source: "flowseal_community",
		priority: 2,
		opt: "--filter-tcp=443 --dpi-desync=fakedsplit --dpi-desync-split-pos=1,sniext+1 --dpi-desync-fakedsplit-mod=altorder=2 --dpi-desync-fooling=ts"
	},
	{
		id: "z1_flowseal_multisplit_ipid0",
		component: "zapret",
		name: "Flowseal 2026: Multisplit (ip-id=zero, sniext+1, midsld)",
		version: "1.0",
		source: "flowseal_community",
		priority: 1,
		opt: "--filter-tcp=443 --ip-id=zero --dpi-desync=multisplit --dpi-desync-split-pos=2,sniext+1,midsld --dpi-desync-split-seqovl=1"
	},
	{
		id: "z1_top_split2_midsld",
		component: "zapret",
		name: "Top Fast: Split2 (midsld)",
		version: "1.0",
		source: "top_verified",
		priority: 1,
		opt: "--filter-tcp=443 --dpi-desync=split2 --dpi-desync-split-pos=midsld"
	},
	{
		id: "z1_top_multisplit_host_endhost",
		component: "zapret",
		name: "Top Universal: Multisplit (1,host+1,midsld,endhost-1)",
		version: "1.0",
		source: "top_verified",
		priority: 1,
		opt: "--filter-tcp=443 --dpi-desync=multisplit --dpi-desync-split-pos=1,host+1,midsld,endhost-1"
	},
	{
		id: "z1_top_hostfakesplit_midsld",
		component: "zapret",
		name: "Top Hostfake: Hostfakesplit (midhost=midsld, badsum)",
		version: "1.0",
		source: "top_verified",
		priority: 2,
		opt: "--filter-tcp=443 --dpi-desync=hostfakesplit --dpi-desync-hostfakesplit-midhost=midsld --dpi-desync-fooling=badsum --dpi-desync-repeats=4"
	},
	{
		id: "z1_pro_multisplit_sniext_seqovl2",
		component: "zapret",
		name: "Pro Multisplit (1,sniext+1,midsld, seqovl=2)",
		version: "1.0",
		source: "pro_batch",
		priority: 1,
		opt: "--filter-tcp=443 --dpi-desync=multisplit --dpi-desync-split-pos=1,sniext+1,midsld --dpi-desync-split-seqovl=2"
	},
	{
		id: "z1_pro_fakedsplit_sniext_badsum",
		component: "zapret",
		name: "Pro Fakedsplit (1,sniext+1, badsum, repeats=6)",
		version: "1.0",
		source: "pro_batch",
		priority: 1,
		opt: "--filter-tcp=443 --dpi-desync=fakedsplit --dpi-desync-split-pos=1,sniext+1 --dpi-desync-fooling=badsum --dpi-desync-repeats=6"
	},
	{
		id: "z1_pro_hostfakesplit_vk_badsum",
		component: "zapret",
		name: "Pro Hostfakesplit (vk.com, badseq/badsum, repeats=4)",
		version: "1.0",
		source: "pro_batch",
		priority: 1,
		opt: "--filter-tcp=443 --dpi-desync=hostfakesplit --dpi-desync-hostfakesplit-mod=host=vk.com --dpi-desync-fooling=badseq,badsum --dpi-desync-repeats=4 --dpi-desync-badseq-increment=0"
	},
	{
		id: "z1_svc_discord_multiport",
		component: "zapret",
		name: "Discord Multi-port (443,2053..8443, multisplit)",
		version: "1.0",
		source: "service_specific",
		priority: 1,
		opt: "--filter-tcp=443,2053,2083,2087,2096,8443 --dpi-desync=multisplit --dpi-desync-split-pos=1,sniext+1,midsld --dpi-desync-split-seqovl=1"
	},
	{
		id: "z1_svc_telegram_ws_mtproto",
		component: "zapret",
		name: "Telegram Web/MTProto (fake,multisplit, badseq/badsum)",
		version: "1.0",
		source: "service_specific",
		priority: 1,
		opt: "--filter-tcp=443 --dpi-desync=fake,multisplit --dpi-desync-split-pos=1,midsld --dpi-desync-repeats=6 --dpi-desync-fooling=badseq,badsum --dpi-desync-badseq-increment=0"
	},
	{
		id: "z1_svc_meta_social_x",
		component: "zapret",
		name: "Instagram/Facebook/X (hostfakesplit ya.ru + badsum)",
		version: "1.0",
		source: "service_specific",
		priority: 1,
		opt: "--filter-tcp=443 --dpi-desync=hostfakesplit --dpi-desync-hostfakesplit-mod=host=ya.ru --dpi-desync-fooling=badseq,badsum --dpi-desync-repeats=4 --dpi-desync-badseq-increment=0"
	},
	{
		id: "z1_elite_hostfakesplit_gosuslugi",
		component: "zapret",
		name: "Elite All-Service: Hostfakesplit (gosuslugi.ru, badseq/badsum)",
		version: "1.0",
		source: "elite_batch",
		priority: 1,
		opt: "--filter-tcp=443 --dpi-desync=hostfakesplit --dpi-desync-hostfakesplit-mod=host=www.gosuslugi.ru --dpi-desync-fooling=badseq,badsum --dpi-desync-repeats=4 --dpi-desync-badseq-increment=0"
	},
	{
		id: "z1_elite_multisplit_sniext_endhost",
		component: "zapret",
		name: "Elite YouTube/All: Multisplit (1,sniext+1,endhost-1, seqovl=1)",
		version: "1.0",
		source: "elite_batch",
		priority: 1,
		opt: "--filter-tcp=443 --dpi-desync=multisplit --dpi-desync-split-pos=1,sniext+1,endhost-1 --dpi-desync-split-seqovl=1"
	},
	{
		id: "z1_elite_fakeddisorder_badsum",
		component: "zapret",
		name: "Elite YouTube/Social: Fakeddisorder (1,midsld, badsum/badseq)",
		version: "1.0",
		source: "elite_batch",
		priority: 1,
		opt: "--filter-tcp=443 --dpi-desync=fakeddisorder --dpi-desync-split-pos=1,midsld --dpi-desync-fooling=badsum,badseq --dpi-desync-repeats=4 --dpi-desync-badseq-increment=0"
	},
	{
		id: "z1_ultra_multisplit_host2_endhost2",
		component: "zapret",
		name: "Ultra Universal: Multisplit (1,host+2,midsld,endhost-2)",
		version: "1.0",
		source: "ultra_batch",
		priority: 1,
		opt: "--filter-tcp=443 --dpi-desync=multisplit --dpi-desync-split-pos=1,host+2,midsld,endhost-2"
	},
	{
		id: "z1_ultra_fakedsplit_sniext_autottl",
		component: "zapret",
		name: "Ultra YouTube/All: Fakedsplit (1,sniext+1, autottl=2, badsum)",
		version: "1.0",
		source: "ultra_batch",
		priority: 1,
		opt: "--filter-tcp=443 --dpi-desync=fake,fakedsplit --dpi-desync-split-pos=1,sniext+1 --dpi-desync-autottl=2 --dpi-desync-fooling=badsum,md5sig --dpi-desync-repeats=6"
	},
	{
		id: "z1_ultra_hostfakesplit_sber_badsum",
		component: "zapret",
		name: "Ultra Social/YouTube: Hostfakesplit (sberbank.ru, badseq/badsum)",
		version: "1.0",
		source: "ultra_batch",
		priority: 1,
		opt: "--filter-tcp=443 --dpi-desync=hostfakesplit --dpi-desync-hostfakesplit-mod=host=www.sberbank.ru --dpi-desync-fooling=badseq,badsum --dpi-desync-repeats=4 --dpi-desync-badseq-increment=0"
	},
	{
		id: "z1_2026q4_hostfake_rutube",
		component: "zapret",
		name: "2026 Q4: Hostfakesplit (rutube.ru, badseq/badsum)",
		version: "1.0",
		source: "top_2026q4",
		priority: 1,
		opt: "--filter-tcp=443 --dpi-desync=hostfakesplit --dpi-desync-hostfakesplit-mod=host=rutube.ru --dpi-desync-fooling=badseq,badsum --dpi-desync-repeats=4 --dpi-desync-badseq-increment=0"
	},
	{
		id: "z1_2026q4_hostfake_maxru",
		component: "zapret",
		name: "2026 Q4: Hostfakesplit (max.ru, badseq/badsum)",
		version: "1.0",
		source: "top_2026q4",
		priority: 1,
		opt: "--filter-tcp=443 --dpi-desync=hostfakesplit --dpi-desync-hostfakesplit-mod=host=max.ru --dpi-desync-fooling=badseq,badsum --dpi-desync-repeats=4 --dpi-desync-badseq-increment=0"
	},
	{
		id: "z1_2026q4_hostfake_dzen",
		component: "zapret",
		name: "2026 Q4: Hostfakesplit (dzen.ru, badseq/badsum)",
		version: "1.0",
		source: "top_2026q4",
		priority: 1,
		opt: "--filter-tcp=443 --dpi-desync=hostfakesplit --dpi-desync-hostfakesplit-mod=host=dzen.ru --dpi-desync-fooling=badseq,badsum --dpi-desync-repeats=4 --dpi-desync-badseq-increment=0"
	},
	{
		id: "z1_2026q4_hostfake_wb",
		component: "zapret",
		name: "2026 Q4: Hostfakesplit (wildberries.ru, badseq/badsum)",
		version: "1.0",
		source: "top_2026q4",
		priority: 1,
		opt: "--filter-tcp=443 --dpi-desync=hostfakesplit --dpi-desync-hostfakesplit-mod=host=www.wildberries.ru --dpi-desync-fooling=badseq,badsum --dpi-desync-repeats=4 --dpi-desync-badseq-increment=0"
	},
	{
		id: "z1_2026q4_hostfake_avito",
		component: "zapret",
		name: "2026 Q4: Hostfakesplit (avito.ru, badseq/badsum)",
		version: "1.0",
		source: "top_2026q4",
		priority: 1,
		opt: "--filter-tcp=443 --dpi-desync=hostfakesplit --dpi-desync-hostfakesplit-mod=host=www.avito.ru --dpi-desync-fooling=badseq,badsum --dpi-desync-repeats=4 --dpi-desync-badseq-increment=0"
	},
	{
		id: "z1_2026q4_hostfake_mailru",
		component: "zapret",
		name: "2026 Q4: Hostfakesplit (mail.ru, badseq/badsum)",
		version: "1.0",
		source: "top_2026q4",
		priority: 1,
		opt: "--filter-tcp=443 --dpi-desync=hostfakesplit --dpi-desync-hostfakesplit-mod=host=mail.ru --dpi-desync-fooling=badseq,badsum --dpi-desync-repeats=4 --dpi-desync-badseq-increment=0"
	},
	{
		id: "z1_2026q4_hostfake_tbank",
		component: "zapret",
		name: "2026 Q4: Hostfakesplit (tbank.ru, badseq/badsum)",
		version: "1.0",
		source: "top_2026q4",
		priority: 1,
		opt: "--filter-tcp=443 --dpi-desync=hostfakesplit --dpi-desync-hostfakesplit-mod=host=www.tbank.ru --dpi-desync-fooling=badseq,badsum --dpi-desync-repeats=4 --dpi-desync-badseq-increment=0"
	},
	{
		id: "z1_2026q4_multisplit_sniext_seq3",
		component: "zapret",
		name: "2026 Q4: Multisplit (1,sniext+1, seqovl=3)",
		version: "1.0",
		source: "top_2026q4",
		priority: 1,
		opt: "--filter-tcp=443 --dpi-desync=multisplit --dpi-desync-split-pos=1,sniext+1 --dpi-desync-split-seqovl=3"
	},
	{
		id: "z1_2026q4_multisplit_sniext_midsld_seq1",
		component: "zapret",
		name: "2026 Q4: Multisplit (1,sniext+1,midsld, seqovl=1)",
		version: "1.0",
		source: "top_2026q4",
		priority: 1,
		opt: "--filter-tcp=443 --dpi-desync=multisplit --dpi-desync-split-pos=1,sniext+1,midsld --dpi-desync-split-seqovl=1"
	},
	{
		id: "z1_2026q4_fakedsplit_autottl_r8",
		component: "zapret",
		name: "2026 Q4: Fake+Fakedsplit (autottl=2, repeats=8, badsum/md5sig)",
		version: "1.0",
		source: "top_2026q4",
		priority: 1,
		opt: "--filter-tcp=443 --dpi-desync=fake,fakedsplit --dpi-desync-autottl=2 --dpi-desync-repeats=8 --dpi-desync-fooling=badsum,md5sig --dpi-desync-split-pos=1,midsld"
	}
];

// Approved Zapret 2 (nfqws2) candidate catalog — completely separate parameter space!
const ZAPRET2_CANDIDATES = [
	{
		id: "z2_multisplit_lua",
		component: "zapret2",
		name: "Zapret2 Multisplit (Lua)",
		version: "2.0",
		source: "approved_catalog",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=multisplit:pos=1,midsld"
	},
	{
		id: "z2_fake_multidisorder_badsum",
		component: "zapret2",
		name: "Zapret2 Fake + Multidisorder (Badsum)",
		version: "2.0",
		source: "approved_catalog",
		priority: 2,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:repeats=6:tcp_ack=-66000 --lua-desync=multidisorder:pos=1,midsld"
	},
	{
		id: "z2_fakedsplit_autottl",
		component: "zapret2",
		name: "Zapret2 Fakedsplit + AutoTTL",
		version: "2.0",
		source: "approved_catalog",
		priority: 3,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=fakedsplit:pos=midsld:ip_autottl=2,3-20"
	},
	{
		id: "z2_hostfakesplit",
		component: "zapret2",
		name: "Zapret2 Hostfakesplit (google.com)",
		version: "2.0",
		source: "approved_catalog",
		priority: 4,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=hostfakesplit:host=www.google.com:badsum"
	},
	{
		id: "z2_zm_hostfakesplit_ozon",
		component: "zapret2",
		name: "Zapret2 ZM: Hostfakesplit (ozon.ru)",
		version: "2.0",
		source: "zapret_manager",
		priority: 2,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=hostfakesplit:host=ozon.ru:badsum"
	},
	{
		id: "z2_zm_multisplit_sniext",
		component: "zapret2",
		name: "Zapret2 ZM: Multisplit (1,sniext+1)",
		version: "2.0",
		source: "zapret_manager",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=multisplit:pos=1,sniext+1"
	},
	{
		id: "z2_bc2_tcpseg_midsld",
		component: "zapret2",
		name: "Zapret2 BC2: TCPseg (0,midsld, ip_id=rnd)",
		version: "2.0",
		source: "zapret2_blockcheck2",
		priority: 3,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=tcpseg:pos=0,midsld:ip_id=rnd:repeats=1"
	},
	{
		id: "z2_bc2_multidisorder_sniext",
		component: "zapret2",
		name: "Zapret2 BC2: Multidisorder (1,sniext+1,midsld)",
		version: "2.0",
		source: "zapret2_blockcheck2",
		priority: 2,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=multidisorder:pos=1,sniext+1,midsld"
	},
	{
		id: "z2_bc2_fakeddisorder_badsum",
		component: "zapret2",
		name: "Zapret2 BC2: Fakeddisorder (midsld, badsum)",
		version: "2.0",
		source: "zapret2_blockcheck2",
		priority: 3,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=fakeddisorder:pos=midsld:badsum"
	},
	{
		id: "z2_owrt_fake_md5_multidisorder",
		component: "zapret2",
		name: "Zapret2 OpenWrt: Fake (tcp_md5/seq) + Multidisorder",
		version: "2.0",
		source: "zapret2_openwrt",
		priority: 2,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:tcp_md5:tcp_seq=-10000 --lua-desync=multidisorder:pos=1,midsld"
	},
	{
		id: "z2_owrt_fake_ttl1_rndsni",
		component: "zapret2",
		name: "Zapret2 OpenWrt: Fake (ttl=1, rndsni) + Multidisorder",
		version: "2.0",
		source: "zapret2_openwrt",
		priority: 2,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:ip_ttl=1:tls_mod=rnd,rndsni,padencap --lua-desync=multidisorder:pos=3"
	},
	{
		id: "z2_owrt_multidisorder_endhost",
		component: "zapret2",
		name: "Zapret2 OpenWrt: Multidisorder (100,midsld,sniext+1,endhost-2)",
		version: "2.0",
		source: "zapret2_openwrt",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=multidisorder:pos=100,midsld,sniext+1,endhost-2,-10"
	},
	{
		id: "z2_2026_multisplit_ipid0",
		component: "zapret2",
		name: "Zapret2 2026: Multisplit (sniext+1,midsld, seqovl=1, ip_id=zero)",
		version: "2.0",
		source: "community_2026",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=multisplit:pos=sniext+1,midsld:seqovl=1:ip_id=zero"
	},
	{
		id: "z2_2026_discord_media_multisplit",
		component: "zapret2",
		name: "Zapret2 2026: Discord/TLS Multi-port Multisplit (ip_id=zero)",
		version: "2.0",
		source: "community_2026",
		priority: 1,
		opt: "--filter-tcp=443,2053,2083,2087,2096,8443 --payload=tls_client_hello --lua-desync=multisplit:pos=1,sniext+1,midsld:ip_id=zero"
	},
	{
		id: "z2_2026_fake_ts_multisplit",
		component: "zapret2",
		name: "Zapret2 2026: Fake (tcp_ts=-600000, ip_id=zero) + Multisplit",
		version: "2.0",
		source: "community_2026",
		priority: 2,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:repeats=6:tcp_ts=-600000:ip_id=zero --lua-desync=multisplit:pos=sniext+1,midsld:seqovl=1:ip_id=zero"
	},
	{
		id: "z2_zm_multidisorder_host2",
		component: "zapret2",
		name: "Zapret2 ZM: Multidisorder (1,host+2,midsld)",
		version: "2.0",
		source: "zapret_manager_z2",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=multidisorder:pos=1,host+2,midsld"
	},
	{
		id: "z2_zm_wssize_multidisorder",
		component: "zapret2",
		name: "Zapret2 ZM: Wssize (1:6) + Multidisorder (sniext/host/endhost)",
		version: "2.0",
		source: "zapret_manager_z2",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=wssize:wsize=1:scale=6 --lua-desync=multidisorder:pos=1,sniext+1,host+1,midsld-2,midsld,midsld+2,endhost-1"
	},
	{
		id: "z2_zm_fakeddisorder_md5",
		component: "zapret2",
		name: "Zapret2 ZM: Fakeddisorder (midsld, tcp_md5)",
		version: "2.0",
		source: "zapret_manager_z2",
		priority: 2,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=fakeddisorder:pos=midsld:tcp_md5"
	},
	{
		id: "z2_zm_hostfakesplit_2gis",
		component: "zapret2",
		name: "Zapret2 ZM: Hostfakesplit (2gis, midhost=host-2, badsum)",
		version: "2.0",
		source: "zapret_manager_z2",
		priority: 2,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=hostfakesplit:midhost=host-2:host=i2.photo.2gis.com:tcp_seq=0:tcp_ack=-66000:badsum"
	},
	{
		id: "z2_zm_fake_zero_multisplit",
		component: "zapret2",
		name: "Zapret2 ZM: Fake (0x00000000) + Multisplit (1,midsld)",
		version: "2.0",
		source: "zapret_manager_z2",
		priority: 2,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=fake:blob=0x00000000:tcp_seq=-10000:tcp_ack=-66000:repeats=2 --lua-desync=multisplit:pos=1,midsld"
	},
	{
		id: "z2_top_multisplit_host_endhost",
		component: "zapret2",
		name: "Zapret2 Top: Multisplit (1,host+1,midsld,endhost-1)",
		version: "2.0",
		source: "top_verified",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=multisplit:pos=1,host+1,midsld,endhost-1"
	},
	{
		id: "z2_top_hostfakesplit_midhost",
		component: "zapret2",
		name: "Zapret2 Top: Hostfakesplit (midhost=midsld, badsum)",
		version: "2.0",
		source: "top_verified",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=hostfakesplit:midhost=midsld:badsum:repeats=4"
	},
	{
		id: "z2_top_tcpseg_sniext",
		component: "zapret2",
		name: "Zapret2 Top: TCPseg (0,sniext+1, ip_id=rnd)",
		version: "2.0",
		source: "top_verified",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=tcpseg:pos=0,sniext+1:ip_id=rnd:repeats=1"
	},
	{
		id: "z2_pro_hostfakesplit_nofake1",
		component: "zapret2",
		name: "Zapret2 Pro: Hostfakesplit (nofake1, midhost=midsld, badsum)",
		version: "2.0",
		source: "pro_batch",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=hostfakesplit:nofake1:midhost=midsld:badsum:repeats=4"
	},
	{
		id: "z2_pro_multisplit_sniext_midsld",
		component: "zapret2",
		name: "Zapret2 Pro: Multisplit (1,sniext+1,midsld)",
		version: "2.0",
		source: "pro_batch",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=multisplit:pos=1,sniext+1,midsld"
	},
	{
		id: "z2_pro_fakedsplit_sniext_badsum",
		component: "zapret2",
		name: "Zapret2 Pro: Fakedsplit (1,sniext+1, badsum)",
		version: "2.0",
		source: "pro_batch",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=fakedsplit:pos=1,sniext+1:badsum"
	},
	{
		id: "z2_svc_discord_multiport_lua",
		component: "zapret2",
		name: "Zapret2 Discord Multi-port (443,2053..8443, multisplit)",
		version: "2.0",
		source: "service_specific",
		priority: 1,
		opt: "--filter-tcp=443,2053,2083,2087,2096,8443 --payload=tls_client_hello --lua-desync=multisplit:pos=1,sniext+1,midsld"
	},
	{
		id: "z2_svc_telegram_mtproto_lua",
		component: "zapret2",
		name: "Zapret2 Telegram TLS/MTProto (multisplit + tcpseg)",
		version: "2.0",
		source: "service_specific",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello,mtproto_initial --lua-desync=multisplit:pos=1,midsld"
	},
	{
		id: "z2_svc_meta_social_twitch_lua",
		component: "zapret2",
		name: "Zapret2 Meta/Twitch/X (hostfakesplit ya.ru + badsum)",
		version: "2.0",
		source: "service_specific",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=hostfakesplit:host=ya.ru:midhost=midsld:badsum:repeats=4"
	},
	{
		id: "z2_elite_hostfakesplit_gosuslugi",
		component: "zapret2",
		name: "Zapret2 Elite: Hostfakesplit (gosuslugi.ru, midhost=midsld, badsum)",
		version: "2.0",
		source: "elite_batch",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=hostfakesplit:host=www.gosuslugi.ru:midhost=midsld:badsum:repeats=4"
	},
	{
		id: "z2_elite_multisplit_sniext_endhost",
		component: "zapret2",
		name: "Zapret2 Elite: Multisplit (1,sniext+1,endhost-1)",
		version: "2.0",
		source: "elite_batch",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=multisplit:pos=1,sniext+1,endhost-1"
	},
	{
		id: "z2_elite_tcpseg_midsld_multi",
		component: "zapret2",
		name: "Zapret2 Elite: TCPseg (0,midsld, ip_id=rnd) + Multisplit (1,sniext+1)",
		version: "2.0",
		source: "elite_batch",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=tcpseg:pos=0,midsld:ip_id=rnd:repeats=1 --lua-desync=multisplit:pos=1,sniext+1"
	},
	{
		id: "z2_ultra_multisplit_2_sniext",
		component: "zapret2",
		name: "Zapret2 Ultra: Multisplit (2,sniext+1,midsld)",
		version: "2.0",
		source: "ultra_batch",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=multisplit:pos=2,sniext+1,midsld"
	},
	{
		id: "z2_ultra_hostfakesplit_vk_midhost",
		component: "zapret2",
		name: "Zapret2 Ultra: Hostfakesplit (vk.com, midhost=midsld, badsum)",
		version: "2.0",
		source: "ultra_batch",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=hostfakesplit:host=vk.com:midhost=midsld:badsum:repeats=4"
	},
	{
		id: "z2_ultra_tcpseg_multidisorder",
		component: "zapret2",
		name: "Zapret2 Ultra: TCPseg (0,midsld) + Multidisorder (1,sniext+1)",
		version: "2.0",
		source: "ultra_batch",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=tcpseg:pos=0,midsld:ip_id=rnd:repeats=1 --lua-desync=multidisorder:pos=1,sniext+1"
	},
	{
		id: "z2_2026q4_hostfake_rutube",
		component: "zapret2",
		name: "Zapret2 2026 Q4: Hostfakesplit (rutube.ru, midhost=midsld, badsum)",
		version: "2.0",
		source: "top_2026q4",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=hostfakesplit:host=rutube.ru:midhost=midsld:badsum:repeats=4"
	},
	{
		id: "z2_2026q4_hostfake_maxru",
		component: "zapret2",
		name: "Zapret2 2026 Q4: Hostfakesplit (max.ru, midhost=midsld, badsum)",
		version: "2.0",
		source: "top_2026q4",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=hostfakesplit:host=max.ru:midhost=midsld:badsum:repeats=4"
	},
	{
		id: "z2_2026q4_hostfake_dzen",
		component: "zapret2",
		name: "Zapret2 2026 Q4: Hostfakesplit (dzen.ru, midhost=midsld, badsum)",
		version: "2.0",
		source: "top_2026q4",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=hostfakesplit:host=dzen.ru:midhost=midsld:badsum:repeats=4"
	},
	{
		id: "z2_2026q4_hostfake_sber",
		component: "zapret2",
		name: "Zapret2 2026 Q4: Hostfakesplit (sberbank.ru, midhost=midsld, badsum)",
		version: "2.0",
		source: "top_2026q4",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=hostfakesplit:host=www.sberbank.ru:midhost=midsld:badsum:repeats=4"
	},
	{
		id: "z2_2026q4_tcpseg_midsld_r2",
		component: "zapret2",
		name: "Zapret2 2026 Q4: TCPseg (0,midsld, ip_id=rnd, repeats=2)",
		version: "2.0",
		source: "top_2026q4",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=tcpseg:pos=0,midsld:ip_id=rnd:repeats=2"
	},
	{
		id: "z2_2026q4_tcpseg_1_r2",
		component: "zapret2",
		name: "Zapret2 2026 Q4: TCPseg (0,1, ip_id=rnd, repeats=2)",
		version: "2.0",
		source: "top_2026q4",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=tcpseg:pos=0,1:ip_id=rnd:repeats=2"
	},
	{
		id: "z2_2026q4_fakedsplit_midsld_badsum",
		component: "zapret2",
		name: "Zapret2 2026 Q4: Fakedsplit (midsld, badsum)",
		version: "2.0",
		source: "top_2026q4",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=fakedsplit:pos=midsld:badsum"
	},
	{
		id: "z2_2026q4_fakeddisorder_sniext",
		component: "zapret2",
		name: "Zapret2 2026 Q4: Fakeddisorder (1,sniext+1, badsum)",
		version: "2.0",
		source: "top_2026q4",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=fakeddisorder:pos=1,sniext+1:badsum"
	},
	{
		id: "z2_2026q4_multisplit_seqovl2",
		component: "zapret2",
		name: "Zapret2 2026 Q4: Multisplit (1,sniext+1, seqovl=2)",
		version: "2.0",
		source: "top_2026q4",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=multisplit:pos=1,sniext+1:seqovl=2"
	},
	{
		id: "z2_2026q4_multidisorder_sniext_end",
		component: "zapret2",
		name: "Zapret2 2026 Q4: Multidisorder (1,sniext+1,endhost-1)",
		version: "2.0",
		source: "top_2026q4",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=multidisorder:pos=1,sniext+1,endhost-1"
	},
	{
		id: "z2_fs_general",
		component: "zapret2",
		name: "Flowseal Z2: general",
		version: "2.0",
		source: "flowseal_z2",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=multisplit:pos=1:seqovl=681"
	},
	{
		id: "z2_fs_alt",
		component: "zapret2",
		name: "Flowseal Z2: general (ALT)",
		version: "2.0",
		source: "flowseal_z2",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:tls_mod=rnd,dupsid,sni=www.google.com:tcp_ts=-600000:ip_id=zero:repeats=5 --lua-desync=fakedsplit:pos=1,sld+1,midsld+1:tcp_ts=-600000:nofake4:ip_id=zero:repeats=5"
	},
	{
		id: "z2_fs_alt2",
		component: "zapret2",
		name: "Flowseal Z2: general (ALT2)",
		version: "2.0",
		source: "flowseal_z2",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=multisplit:pos=2:seqovl=652"
	},
	{
		id: "z2_fs_alt3",
		component: "zapret2",
		name: "Flowseal Z2: general (ALT3)",
		version: "2.0",
		source: "flowseal_z2",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:tls_mod=rnd,dupsid,sni=www.google.com:tcp_ts=-600000 --lua-desync=hostfakesplit:host=www.google.com:tcp_ts=-600000"
	},
	{
		id: "z2_fs_alt4",
		component: "zapret2",
		name: "Flowseal Z2: general (ALT4)",
		version: "2.0",
		source: "flowseal_z2",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:tcp_seq=1000:tcp_ack=-66000:tcp_ts_up:repeats=6 --lua-desync=multisplit"
	},
	{
		id: "z2_fs_alt5",
		component: "zapret2",
		name: "Flowseal Z2: general (ALT5)",
		version: "2.0",
		source: "flowseal_z2",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=syndata --lua-desync=fake:blob=fake_default_tls:tls_mod=rnd,dupsid,sni=www.google.com:tcp_seq=-10000:tcp_ack=-66000:ip_id=zero:repeats=7 --lua-desync=fake:blob=0x00000000:tcp_seq=-10000:tcp_ack=-66000:ip_id=zero:repeats=3 --lua-desync=multidisorder:pos=1,midsld:ip_id=zero"
	},
	{
		id: "z2_fs_alt7",
		component: "zapret2",
		name: "Flowseal Z2: general (ALT7)",
		version: "2.0",
		source: "flowseal_z2",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=multisplit:pos=2,sld+2,midsld+2,endhost-3:seqovl=600"
	},
	{
		id: "z2_fs_alt8",
		component: "zapret2",
		name: "Flowseal Z2: general (ALT8)",
		version: "2.0",
		source: "flowseal_z2",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:tcp_seq=2:tcp_ack=-66000:tcp_ts_up:repeats=6"
	},
	{
		id: "z2_fs_alt9",
		component: "zapret2",
		name: "Flowseal Z2: general (ALT9)",
		version: "2.0",
		source: "flowseal_z2",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=hostfakesplit:host=www.google.com:tcp_ts=-600000:repeats=4"
	},
	{
		id: "z2_fs_alt10",
		component: "zapret2",
		name: "Flowseal Z2: general (ALT10)",
		version: "2.0",
		source: "flowseal_z2",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:tcp_ts=-600000:repeats=6"
	},
	{
		id: "z2_fs_alt11",
		component: "zapret2",
		name: "Flowseal Z2: general (ALT11)",
		version: "2.0",
		source: "flowseal_z2",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:tcp_ts=-600000:repeats=8 --lua-desync=multisplit:pos=1:seqovl=681"
	},
	{
		id: "z2_fs_alt13",
		component: "zapret2",
		name: "Flowseal Z2: general (ALT13)",
		version: "2.0",
		source: "flowseal_z2",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:tcp_ts=-600000:repeats=7 --lua-desync=multisplit:pos=1:seqovl=681"
	},
	{
		id: "z2_fs_alt14",
		component: "zapret2",
		name: "Flowseal Z2: general (ALT14)",
		version: "2.0",
		source: "flowseal_z2",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:tls_mod=rnd,dupsid,sni=www.google.com:tcp_seq=-10000:tcp_ack=-66000:ip_id=zero:repeats=7 --lua-desync=multidisorder:pos=1,midsld"
	},
	{
		id: "z2_fs_fake_tls_auto",
		component: "zapret2",
		name: "Flowseal Z2: general (FAKE TLS AUTO)",
		version: "2.0",
		source: "flowseal_z2",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=fake:blob=0x00000000:tcp_seq=-10000:tcp_ack=-66000:repeats=11 --lua-desync=fake:blob=fake_default_tls:tls_mod=rnd,dupsid,sni=www.google.com:tcp_seq=-10000:tcp_ack=-66000:repeats=11 --lua-desync=multidisorder:pos=1,midsld"
	},
	{
		id: "z2_fs_fake_tls_auto_alt",
		component: "zapret2",
		name: "Flowseal Z2: general (FAKE TLS AUTO ALT)",
		version: "2.0",
		source: "flowseal_z2",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:tls_mod=rnd,dupsid,sni=www.google.com:tcp_seq=2:tcp_ack=-66000:tcp_ts_up:repeats=8 --lua-desync=fakedsplit:pos=1,sld+2,midsld-1:nofake4:tcp_seq=2:tcp_ack=-66000:tcp_ts_up:repeats=8"
	},
	{
		id: "z2_fs_fake_tls_auto_alt2",
		component: "zapret2",
		name: "Flowseal Z2: general (FAKE TLS AUTO ALT2)",
		version: "2.0",
		source: "flowseal_z2",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:tls_mod=rnd,dupsid,sni=www.google.com:tcp_seq=10000000:tcp_ack=-66000:repeats=8 --lua-desync=multisplit:pos=1:seqovl=681"
	},
	{
		id: "z2_fs_fake_tls_auto_alt3",
		component: "zapret2",
		name: "Flowseal Z2: general (FAKE TLS AUTO ALT3)",
		version: "2.0",
		source: "flowseal_z2",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=fake:blob=0x00000000:tcp_ts=-600000:ip_id=zero:repeats=11 --lua-desync=fake:blob=fake_default_tls:tls_mod=rnd,dupsid,sni=www.google.com:tcp_ts=-600000:repeats=8 --lua-desync=multisplit:pos=1,midsld-1,endhost-1:seqovl=717"
	},
	{
		id: "z2_fs_fake_tls_auto_alt4",
		component: "zapret2",
		name: "Flowseal Z2: general (FAKE TLS AUTO ALT4)",
		version: "2.0",
		source: "flowseal_z2",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=fake:blob=0x00000000:tcp_seq=-10000:tcp_ack=-66000:ip_id=zero:repeats=6 --lua-desync=fake:blob=fake_default_tls:tls_mod=rnd,dupsid,sni=www.google.com:tcp_seq=-10000:tcp_ack=-66000:ip_id=zero:repeats=5 --lua-desync=multisplit:pos=sld,sld+3,endhost-1:seqovl=600:ip_id=zero"
	},
	{
		id: "z2_ig_golden_1",
		component: "zapret2",
		name: "Igareck Golden #1: fake + multisplit (TS)",
		version: "2.0",
		source: "igareck_golden",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:tcp_ts=-1000:repeats=1 --lua-desync=multisplit:pos=1,midsld"
	},
	{
		id: "z2_ig_golden_2",
		component: "zapret2",
		name: "Igareck Golden #2: fake + multisplit (TS)",
		version: "2.0",
		source: "igareck_golden",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:tcp_ts=-1000:repeats=1 --lua-desync=multisplit:pos=1,midsld,1220"
	},
	{
		id: "z2_ig_golden_3",
		component: "zapret2",
		name: "Igareck Golden #3: fake + multisplit (TS)",
		version: "2.0",
		source: "igareck_golden",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:tcp_ts=-1000:repeats=1 --lua-desync=multisplit:pos=1,sniext+1,host+1,midsld-2,midsld,midsld+2,endhost-1"
	},
	{
		id: "z2_ig_golden_6",
		component: "zapret2",
		name: "Igareck Golden #6: fake + multisplit (SEQ)",
		version: "2.0",
		source: "igareck_golden",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:tcp_seq=1000000:repeats=1 --lua-desync=multisplit:pos=1,midsld"
	},
	{
		id: "z2_ig_golden_10",
		component: "zapret2",
		name: "Igareck Golden #10: fake + multisplit (SEQ)",
		version: "2.0",
		source: "igareck_golden",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:tcp_seq=1000000:repeats=1 --lua-desync=multisplit:pos=1,sniext+1,host+1,midsld-2,midsld,midsld+2,endhost-1"
	},
	{
		id: "z2_ig_golden_12",
		component: "zapret2",
		name: "Igareck Golden #12: fake + multisplit (TS+SEQ)",
		version: "2.0",
		source: "igareck_golden",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:tcp_ts=-1000:tcp_seq=1000000:repeats=1 --lua-desync=multisplit:pos=1,midsld"
	},
	{
		id: "z2_ig_golden_13",
		component: "zapret2",
		name: "Igareck Golden #13: fake + multisplit (TS+SEQ)",
		version: "2.0",
		source: "igareck_golden",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:tcp_ts=-1000:tcp_seq=1000000:repeats=1 --lua-desync=multisplit:pos=1,sniext+1,host+1,midsld-2,midsld,midsld+2,endhost-1"
	},
	{
		id: "z2_ig_golden_14",
		component: "zapret2",
		name: "Igareck Golden #14: multisplit + multisplit (TS)",
		version: "2.0",
		source: "igareck_golden",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=multisplit:blob=fake_default_tls:tcp_ts=-1000:pos=2:nodrop:repeats=1 --lua-desync=multisplit:pos=1,midsld"
	},
	{
		id: "z2_ig_golden_15",
		component: "zapret2",
		name: "Igareck Golden #15: multisplit + multisplit (TS)",
		version: "2.0",
		source: "igareck_golden",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=multisplit:blob=fake_default_tls:tcp_ts=-1000:pos=2:nodrop:repeats=1 --lua-desync=multisplit:pos=1,midsld,1220"
	},
	{
		id: "z2_ig_golden_16",
		component: "zapret2",
		name: "Igareck Golden #16: multisplit + multisplit (TS)",
		version: "2.0",
		source: "igareck_golden",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=multisplit:blob=fake_default_tls:tcp_ts=-1000:pos=2:nodrop:repeats=1 --lua-desync=multisplit:pos=1,sniext+1,host+1,midsld-2,midsld,midsld+2,endhost-1"
	},
	{
		id: "z2_ig_golden_21",
		component: "zapret2",
		name: "Igareck Golden #21: fake + multidisorder (TS)",
		version: "2.0",
		source: "igareck_golden",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:tcp_ts=-1000:repeats=1 --lua-desync=multidisorder:pos=2,midsld:seqovl=1"
	},
	{
		id: "z2_ig_golden_22",
		component: "zapret2",
		name: "Igareck Golden #22: hostfakesplit (TS)",
		version: "2.0",
		source: "igareck_golden",
		priority: 1,
		opt: "--filter-tcp=443 --payload=tls_client_hello --lua-desync=hostfakesplit:host=google.com:tcp_ts=-1000:repeats=1"
	}
];

function get_candidates_for_component(component) {
	if (component == "zapret") return ZAPRET_CANDIDATES;
	if (component == "zapret2") return ZAPRET2_CANDIDATES;
	return [];
}

// Check compatibility and detect parameter conflicts before running sandbox
function check_compatibility(candidate, comp_info) {
	if (!candidate || !comp_info)
		return { ok: false, reason: "Missing candidate or component info" };
	if (candidate.component != comp_info.component)
		return { ok: false, reason: "Component mismatch: cannot mix zapret and zapret2 parameters" };
	if (!comp_info.installed)
		return { ok: false, reason: comp_info.component + " is not installed" };

	let opt = common.as_string(candidate.opt);
	if (length(common.trim_str(opt)) == 0)
		return { ok: false, reason: "Empty strategy options" };

	// Detect cross-component parameter leakage
	if (candidate.component == "zapret" && match(opt, /--lua-desync=/))
		return { ok: false, reason: "Zapret 2 (--lua-desync) parameter used in Zapret 1 candidate" };
	if (candidate.component == "zapret2" && match(opt, /--dpi-desync=/))
		return { ok: false, reason: "Zapret 1 (--dpi-desync) parameter used in Zapret 2 candidate" };

	if (comp_info.validator && type(comp_info.validator.validate_strategy) == "function") {
		let v = comp_info.validator.validate_strategy(comp_info.validator_kind, opt);
		if (v && v.valid === false)
			return { ok: false, reason: v.error || v.message || "Validator rejected strategy" };
	}
	return { ok: true };
}

// Normalize metrics to 0..100 and compute weighted score:
// Score = 0.40*A + 0.25*S + 0.15*P + 0.10*L + 0.10*R
function score_measurement(measurement) {
	let m = (measurement && measurement.metrics) || {};
	let available = measurement && measurement.available === true;

	let A = available ? int(m.availability_pct || 0) : 0;
	let S = available ? int(m.stability_pct || 0) : 0;

	// Performance (throughput): 0 KB/s -> 0, >= 2000 KB/s -> 100
	let speed = int(m.avg_speed_kbps || 0);
	let P = available ? (speed >= 2000 ? 100 : int((speed * 100) / 2000)) : 0;
	if (available && P < 30 && speed > 0) P = 30; // small control responses still count

	// Latency: <= 100ms -> 100, >= 2000ms -> 0
	let lat = int(m.avg_latency_ms || 0);
	let L = 0;
	if (available) {
		if (lat <= 100) L = 100;
		else if (lat >= 2000) L = 0;
		else L = int(((2000 - lat) * 100) / 1900);
	}

	// Resource efficiency: lower CPU & RAM usage -> higher score
	let cpu = int(m.cpu_pct || 0);
	let ram = int(m.mem_used_pct || 0);
	let R = 100 - int((cpu * 0.6) + (ram * 0.4));
	if (R < 0) R = 0;
	if (R > 100) R = 100;

	let raw_score = int((0.40 * A) + (0.25 * S) + (0.15 * P) + (0.10 * L) + (0.10 * R));
	if (raw_score < 0) raw_score = 0;
	if (raw_score > 100) raw_score = 100;

	let warnings = [];
	if (cpu >= 75) push(warnings, "High CPU load during test (" + cpu + "%)");
	if (ram >= 85) push(warnings, "High RAM usage during test (" + ram + "%)");
	if (available && S < 70) {
		push(warnings, "Unstable repeatability (" + S + "%)");
		raw_score = raw_score > 10 ? (raw_score - 10) : 0;
	}

	return {
		score: available ? raw_score : 0,
		recommended: available && raw_score >= 50,
		breakdown: {
			availability: A,
			stability: S,
			performance: P,
			latency: L,
			resources: R
		},
		warnings
	};
}

// Evaluate confidence & lifecycle status based on historical trials
function evaluate_confidence(stats) {
	let trials = int(stats.trials || 0);
	let successes = int(stats.successes || 0);
	let avg_score = int(stats.avg_score || 0);
	let last_tested = int(stats.last_tested || 0);
	let now = time();

	if (trials == 0)
		return { confidence: 0, category: "new", status: "NEW" };

	let pass_ratio = int((successes * 100) / trials);
	let confidence = trials >= 3 ? 90 : (trials == 2 ? 70 : 45);
	if (pass_ratio > 0 && pass_ratio < 80)
		confidence = int(confidence * 0.6);

	if (last_tested > 0 && (now - last_tested) > OUTDATED_AGE_SEC)
		return { confidence, category: "outdated", status: "OUTDATED" };

	if (successes == 0) {
		return {
			confidence,
			category: trials >= 2 ? "low_score_high_confidence" : "low_score_low_confidence",
			status: trials >= 2 ? "ARCHIVED" : "FAILED"
		};
	}

	if (pass_ratio < 70)
		return { confidence, category: "unstable", status: "UNSTABLE" };

	if (avg_score >= 70 && confidence >= 70)
		return { confidence, category: "high_score_high_confidence", status: "VERIFIED" };

	if (avg_score >= 70 && confidence < 70)
		return { confidence, category: "high_score_low_confidence", status: "VERIFIED" };

	return { confidence, category: "low_score_high_confidence", status: "ARCHIVED" };
}

// Select candidates to run for a given mode: quick | full | smart | retest
function select_candidates(component, mode, best_entry, history_stats) {
	let all = get_candidates_for_component(component);
	if (length(all) == 0) return [];

	if (mode == "retest" && best_entry && best_entry.strategy_id) {
		for (let c in all) {
			if (c.id == best_entry.strategy_id)
				return [ c ];
		}
		return [ all[0] ];
	}

	if (mode == "quick") {
		let out = [];
		for (let i = 0; i < length(all) && i < 3; i++)
			push(out, all[i]);
		return out;
	}

	if (mode == "full")
		return all;

	// Smart mode: prioritize NEW, high_score_low_confidence, OUTDATED; skip ARCHIVED unless all archived
	let stats_map = history_stats || {};
	let prioritized = [];
	for (let c in all) {
		let st = stats_map[c.id] || { trials: 0, successes: 0, avg_score: 0, last_tested: 0 };
		let conf = evaluate_confidence(st);
		if (conf.status == "ARCHIVED")
			continue;
		let weight = 50;
		if (conf.status == "NEW") weight = 90 - (c.priority * 5);
		else if (conf.category == "high_score_low_confidence") weight = 95;
		else if (conf.status == "OUTDATED") weight = 85;
		else if (conf.status == "UNSTABLE") weight = 60;
		else if (conf.status == "VERIFIED") weight = 40;
		push(prioritized, { candidate: c, weight });
	}
	if (length(prioritized) == 0)
		return [ all[0] ];

	sort(prioritized, function(a, b) { return b.weight - a.weight; });
	let selected = [];
	for (let i = 0; i < length(prioritized) && i < 4; i++)
		push(selected, prioritized[i].candidate);
	return selected;
}

// Generate human-readable Smart Recommendation explanation
function build_recommendation(service_name, best_entry, current_score) {
	if (!best_entry || !best_entry.recommended) {
		return {
			action: "none",
			summary: "No verified working strategy found yet for " + service_name,
			reasons: [ "Run Quick or Smart DPI Lab test to evaluate available strategies." ],
			should_replace: false
		};
	}

	let reasons = [];
	let bd = best_entry.breakdown || {};
	if (int(bd.availability || 0) >= 90)
		push(reasons, "Service availability confirmed by repeated checks.");
	if (int(bd.stability || 0) >= 85)
		push(reasons, "Connection stability is higher than alternatives.");
	if (int(bd.resources || 0) >= 70)
		push(reasons, "CPU and RAM load remain within safe limits.");
	if (int(best_entry.avg_latency_ms || 0) > 0 && int(best_entry.avg_latency_ms) <= 350)
		push(reasons, sprintf("Low connection latency (%d ms).", int(best_entry.avg_latency_ms)));

	let cur = int(current_score || 0);
	let delta = int(best_entry.score || 0) - cur;
	let should_replace = cur == 0 || delta >= MIN_IMPROVEMENT_DELTA;

	let summary = should_replace
		? sprintf("Recommended %s (%s) with score %d/100.", best_entry.component, best_entry.strategy_name, int(best_entry.score))
		: sprintf("Current strategy performs similarly (gain %+d pts < %d threshold). Automatic replacement not required.", delta, MIN_IMPROVEMENT_DELTA);

	return {
		action: should_replace ? "apply_recommended" : "keep_current",
		summary,
		reasons,
		should_replace,
		score_delta: delta
	};
}

return {
	ZAPRET_CANDIDATES,
	ZAPRET2_CANDIDATES,
	MIN_IMPROVEMENT_DELTA,
	get_candidates_for_component,
	check_compatibility,
	score_measurement,
	evaluate_confidence,
	select_candidates,
	build_recommendation
};
