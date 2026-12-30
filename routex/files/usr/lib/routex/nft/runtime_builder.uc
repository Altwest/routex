// Runtime nftables set retention and rebuild helpers.
// Uses: nft.set_builder, nft.reload_sets.
let set_builder = require("nft.set_builder");
let reload_sets = require("nft.reload_sets");

function collect_retained_definitions(sections, helpers) {
	let definitions = {};
	for (let section in sections) {
		if (!helpers.should_retain(section))
			continue;
		let defs = set_builder.section_set_definitions(helpers.section_sets(section));
		for (let k in keys(defs))
			definitions[k] = defs[k];
	}
	return definitions;
}

function load_retained_sets(table, sections, helpers) {
	let definitions = collect_retained_definitions(sections, helpers);
	if (!length(keys(definitions)))
		return null;
	return reload_sets.load(table, definitions);
}

return {
	collect_retained_definitions,
	load_retained_sets
};
