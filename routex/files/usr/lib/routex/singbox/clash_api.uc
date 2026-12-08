// Clash API shared by RouteX dashboard, monitoring and node selection.
// Bound to loopback (127.0.0.1:9090) by default; LAN exposure requires explicit opt-in and secret.
let common=require("core.common");
function config(settings,address) {
	let s=common.object_or_empty(settings);
	let v=lc(common.as_string(s.clash_api_lan_enabled));
	let lan_enabled=(v=="1" || v=="true" || v=="yes" || v=="on");
	let secret=common.as_string(s.clash_api_secret||"");
	let controller=lan_enabled && secret!="" ? common.as_string(address||"") : "";
	let cfg={external_controller:(controller!=""?controller:"127.0.0.1")+":9090"};
	if(secret!="")cfg.secret=secret;
	return cfg;
}
function apply(value,settings,address) {
	value.experimental=common.object_or_empty(value.experimental);
	let expected=config(settings,address),previous=value.experimental.clash_api;
	if(type(previous)=="object" && length(keys(previous))==length(keys(expected)) && previous.external_controller==expected.external_controller && previous.secret==expected.secret)return false;
	value.experimental.clash_api=expected;
	return true;
}
function reconcile(path,settings,address) {
	let fs=require("fs"),provenance=require("singbox.provenance"),store=require("singbox.failure_store");
	let value=common.read_json_file(path);
	if(type(value)!="object")return false;
	let origins=provenance.load(path),base=store.load(path);
	// Never publish a corrected config while leaving digest-bound metadata stale.
	if(fs.lstat(path+".provenance.json") && !origins)return false;
	if(fs.lstat(path+".failure-policy.json") && !base)return false;
	if(!apply(value,settings,address))return true;
	if(!common.write_json_file(path,value))return false;
	if(origins && !provenance.save(path,origins))return false;
	if(base) {
		apply(base.config,settings,address);
		if(!store.save_base(path,base.config,base.sections))return false;
	}
	return true;
}
return {config,apply,reconcile};
