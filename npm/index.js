"use strict";

const path = require("path");

const arch = { x64: "x86_64", arm64: "aarch64" }[process.arch];
if (process.platform !== "linux" || !arch) {
	throw new Error(`git-add-all-safe has no binary for ${process.platform} on ${process.arch}`);
}

// The path of the git-add-all-safe binary
module.exports = path.join(__dirname, "bin", arch, "git-add-all-safe");
