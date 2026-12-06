import { defineConfig } from "vite";

export default defineConfig({
  server: {
    // Bind explicitly to IPv4 loopback so http://localhost and http://127.0.0.1 both work on Windows.
    host: "127.0.0.1",
    port: 5173,
    strictPort: true,
  },
  preview: {
    host: "127.0.0.1",
    port: 4173,
  },
});
