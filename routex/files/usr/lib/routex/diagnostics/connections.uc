// Clash API connection shaping for RouteX consumers.
// Tachyon Core 0.7.6 can retain DNS queries arriving at the direct dns-in
// inbound indefinitely. They are useful to the core, but not to the RouteX
// dashboard and make its polled payload grow without bound.
const DASHBOARD_HIDDEN_TYPE = "direct/dns-in";

function is_dashboard_hidden(connection) {
	return type(connection) == "object" &&
		type(connection.metadata) == "object" &&
		connection.metadata.type == DASHBOARD_HIDDEN_TYPE;
}

function filter_dashboard_payload(value) {
	let connections = [];
	for (let connection in value.connections)
		if (!is_dashboard_hidden(connection))
			push(connections, connection);
	value.connections = connections;
	return value;
}

return {
	filter_dashboard_payload,
	is_dashboard_hidden
};
