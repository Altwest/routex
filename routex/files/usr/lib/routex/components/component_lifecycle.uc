// Optional DPI component (zapret, zapret2, byedpi) lifecycle and idempotency helpers.
// Depends on: components.package_transaction, components.action_verify.

let package_transaction = require("components.package_transaction");
let action_verify = require("components.action_verify");

function as_string(value) {
	return value == null ? "" : "" + value;
}

const COMPONENT_SPECS = {
	zapret: {
		component: "zapret",
		package_name: "zapret",
		label: "zapret",
		runtime_rel: "/providers/zapret/runtime.uc"
	},
	zapret2: {
		component: "zapret2",
		package_name: "zapret2",
		label: "zapret2",
		runtime_rel: "/providers/zapret2/runtime.uc"
	},
	byedpi: {
		component: "byedpi",
		package_name: "byedpi",
		label: "ByeDPI",
		runtime_rel: "/providers/byedpi/runtime.uc"
	}
};

function get_spec(component) {
	return COMPONENT_SPECS[as_string(component)] || null;
}

// Plan idempotent install/upgrade for an optional DPI component.
function plan_install(component, state) {
	state = state || {};
	let spec = get_spec(component);
	if (!spec)
		return { ok: false, action: "error", error: "unknown_component" };
	let cur = trim(as_string(state.current_version));
	let target = trim(as_string(state.target_version));
	if (state.installed && cur != "" && target != "" && cur == target && !state.force) {
		return {
			ok: true,
			action: "noop",
			changed: 0,
			status: "latest",
			message: spec.label + " is already installed (" + cur + ")"
		};
	}
	return {
		ok: true,
		action: state.installed ? "upgrade" : "install",
		changed: 1,
		spec
	};
}

// Plan idempotent removal for an optional DPI component.
function plan_remove(component, state) {
	state = state || {};
	let spec = get_spec(component);
	if (!spec)
		return { ok: false, action: "error", error: "unknown_component" };
	if (!state.pkg_installed) {
		if (state.provider_installed) {
			return {
				ok: false,
				action: "refuse",
				error: "outside_package_manager",
				message: spec.label + " exists outside the package manager and was not removed automatically"
			};
		}
		return {
			ok: true,
			action: "noop",
			changed: 0,
			message: spec.label + " is already removed"
		};
	}
	return {
		ok: true,
		action: "remove",
		changed: 1,
		spec
	};
}

// Execute removal of an optional component with package-manager command generation
// and strict post-removal verification.
function execute_optional_remove(opts) {
	opts = opts || {};
	let component = as_string(opts.component);
	let package_name = as_string(opts.package_name || component);
	let label = as_string(opts.label || component);
	let is_apk = !!opts.is_apk;

	let pkg_installed = type(opts.is_installed_fn) == "function" ? !!opts.is_installed_fn(package_name) : false;
	let provider_installed = type(opts.provider_installed_fn) == "function" ? !!opts.provider_installed_fn() : false;
	let plan = plan_remove(component, { pkg_installed, provider_installed });

	if (plan.action == "noop") {
		return {
			ok: true,
			changed: 0,
			message: plan.message,
			already_removed: true
		};
	}
	if (!plan.ok) {
		return {
			ok: false,
			changed: 0,
			error: plan.error,
			message: plan.message
		};
	}

	let cmd = package_transaction.remove_command(is_apk, package_name, false);
	let cmd_ok = type(opts.run_fn) == "function" ? !!opts.run_fn("Removing " + label + " package", cmd) : false;

	let post = action_verify.verify_package_absent(package_name, opts.is_installed_fn, opts.provider_installed_fn);
	if (!cmd_ok) {
		if (!post.ok) {
			return {
				ok: false,
				changed: 0,
				error: "remove_failed",
				message: "Failed to remove " + label + " package"
			};
		}
		if (type(opts.log_fn) == "function")
			opts.log_fn("Package " + label + " was removed despite package manager deinstall script failure; continuing", "warn");
	}

	if (post.provider_present) {
		return {
			ok: false,
			changed: 0,
			error: "provider_still_present",
			message: label + " package was removed, but provider files are still present"
		};
	}

	return {
		ok: true,
		changed: 1,
		message: label + " package has been removed",
		already_removed: false
	};
}

return {
	COMPONENT_SPECS,
	get_spec,
	plan_install,
	plan_remove,
	execute_optional_remove
};
