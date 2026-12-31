"use strict";

const path = require("path");

// The statically linked binary for this machine, which needs no other libraries
function getStaticBinaryPath() {
	const arch = { x64: "x86_64", arm64: "aarch64" }[process.arch];
	if (process.platform !== "linux" || !arch) {
		throw new Error(`git-add-all-safe has no binary for ${process.platform} on ${process.arch}`);
	}
	return path.join(__dirname, "bin", arch, "git-add-all-safe");
}

module.exports = { getStaticBinaryPath };
