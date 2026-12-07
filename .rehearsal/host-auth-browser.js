const result = await page.eval("(" + (async (key) => {
  const email = "rehearsal-host-" + location.port + "@example.test";
  const password = crypto.randomUUID() + "Aa1";
  const post = (path, body) => fetch(path, {
    method: "POST",
    headers: { apikey: key, "Content-Type": "application/json" },
    body: JSON.stringify(body),
    redirect: "error",
  });
  const signupResponse = await post("/auth/v1/signup", { email, password, data: { full_name: "Rehearsal Auth Host" } });
  const signup = await signupResponse.json();
  if (!signupResponse.ok) return { signup: signupResponse.status, code: signup.error_code ?? signup.code };
  const loginResponse = await post("/auth/v1/token?grant_type=password", { email, password });
  const login = await loginResponse.json();
  if (!loginResponse.ok) return { signup: signupResponse.status, login: loginResponse.status, code: login.error_code ?? login.code };
  const userResponse = await fetch("/auth/v1/user", { headers: { apikey: key, Authorization: "Bearer " + login.access_token }, redirect: "error" });
  const user = await userResponse.json();
  if (!userResponse.ok || user.id !== login.user?.id || user.id !== (signup.user?.id ?? signup.id)) {
    return { signup: signupResponse.status, login: loginResponse.status, user: userResponse.status, match: false };
  }
  const fragment = new URLSearchParams({
    access_token: login.access_token, refresh_token: login.refresh_token,
    expires_in: String(login.expires_in), token_type: login.token_type, type: "signup",
  });
  history.replaceState(history.state, "", "/#" + fragment);
  return { signup: signupResponse.status, login: loginResponse.status, user: userResponse.status, host: user.id };
}).toString() + ")(" + JSON.stringify(anonKey) + ")");
console.log(JSON.stringify(result));
