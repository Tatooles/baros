import { defineConfig } from "astro/config";
import tailwindcss from "@tailwindcss/vite";

export default defineConfig({
  site: "https://baros.fit",
  trailingSlash: "never",
  vite: {
    plugins: [tailwindcss()],
  },
});
