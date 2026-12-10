// Launcher: starts the gasless relayer with the throwaway relayer key from
// .keys.local.json (gitignored). The key never appears on a command line.
import { readFileSync } from "node:fs";
import { spawn } from "node:child_process";

const keys = JSON.parse(
  readFileSync("/home/hatch/workspace/aevum-build/.keys.local.json", "utf8")
);
const child = spawn("node", ["relayer.mjs"], {
  cwd: "/home/hatch/workspace/aevum-build/demo",
  env: {
    ...process.env,
    RELAYER_KEY: keys.relayer.key,
    INVOICEPAY: "0x8761FCa68debAFdf8417F4c5734d209978d49892",
    RPC_URL: "https://rpc-test.qday.info",
    PORT: "8787",
  },
  stdio: "inherit",
});
child.on("exit", (code) => process.exit(code ?? 0));
