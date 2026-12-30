"use strict";
window.broLocalPanel = (() => {
  if (window.broSidecar) {
    const token =
      window.__ANTIGRAVITY_SIDECAR_CONFIG__?.token ??
      new URLSearchParams(
        window.__ANTIGRAVITY_SIDECAR_SEARCH__ || location.search,
      ).get("token");
    return async (name, args) => {
      const response = await fetch("/api", {
        method: "POST",
        redirect: "error",
        cache: "no-store",
        headers: {
          "Content-Type": "application/json",
          "X-Sidecar-Token": token || "",
        },
        body: JSON.stringify({ name, arguments: args }),
      });
      const result = await response.json();
      if (!response.ok || result.error)
        throw new Error(result.error || "请从 Antigravity 重新打开布洛");
      return result;
    };
  }
  const secret = location.hash.slice(1);
  const independent = /^\/(workspace|thread|directory)$/.test(
    location.pathname,
  );
  const message = "分栏已断开。请在原对话里重新打开布洛分栏。";
  if (!/^[\w-]{42,45}$/.test(secret))
    return async () => {
      throw new Error(message);
    };
  return async (name, args) => {
    if (independent) {
      const result = await fetch("/api", {
        method: "POST",
        cache: "no-store",
        credentials: "omit",
        redirect: "error",
        referrerPolicy: "no-referrer",
        headers: {
          "Content-Type": "application/json",
          Authorization: "Bearer " + secret,
        },
        body: JSON.stringify({ name, arguments: args }),
      }).catch(() => null);
      if (!result) throw new Error(message);
      const data = await result.json();
      if (!result.ok || data.error) throw new Error(data.error || message);
      return data;
    }
    const open = name === "bro_open";
    if (!open && name !== "bro_ui") throw new Error(message);
    const result = await fetch(open ? "/open" : "/view", {
      method: "POST",
      cache: "no-store",
      credentials: "omit",
      redirect: "error",
      referrerPolicy: "no-referrer",
      headers: {
        "Content-Type": "application/json",
        Authorization: "Bearer " + secret,
      },
      body: JSON.stringify(open ? { page: args.page } : {}),
    }).catch(() => null);
    if (!result?.ok) throw new Error(message);
    const data = await result.json();
    if (data.error) throw new Error(data.error);
    return data;
  };
})();
