// Kernel nftables state verification helpers (tables and sets).
// Uses: nft.exec.
let nft_exec = require("nft.exec");

function as_string(value) {
	return value == null ? "" : "" + value;
}

function table_inventory() {
	let raw = nft_exec.command_output_from_args([ "nft", "-j", "list", "tables" ]);
	if (raw == "")
		return null;
	try {
		let parsed = json(raw);
		if (type(parsed) != "object" || type(parsed.nftables) != "array")
			return null;
		return parsed;
	}
	catch (e) {
		return null;
	}
}

function table_present_in_inventory(inventory, table) {
	if (type(inventory) != "object" || type(inventory.nftables) != "array")
		return false;
	for (let entry in inventory.nftables)
		if (type(entry.table) == "object" && entry.table.family == "inet" && entry.table.name == table)
			return true;
	return false;
}

function set_present(table, name) {
	return nft_exec.run_args_quiet([ "nft", "list", "set", "inet", as_string(table), as_string(name) ]);
}

function verify_sets(table, names) {
	for (let name in names)
		if (!set_present(table, name))
			return false;
	return true;
}

return {
	table_inventory,
	table_present_in_inventory,
	set_present,
	verify_sets
};
