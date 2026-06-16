// Ikimina frontend production environment — TARGET: server 10.10.73.8 (HTTP).
// build_images.sh swaps this file in for src/environments/environment.prod.ts
// before the production build, then restores the original.
//
// These values are BAKED INTO THE JS at build time. If the server IP changes,
// edit this file and rebuild the frontend image.
export const environment = {
  production: true,
  apiUrl: '/api',
  // [GoR-SSO] Single-origin: browser hits the SPA host (:8180); nginx proxies
  // [GoR-SSO] /oauth2 + /login to the backend, and X-Forwarded-* let Spring derive
  // [GoR-SSO] redirect_uri as http://10.10.73.8:8180/login/oauth2/code/gor.
  ssoLoginUrl: 'http://10.10.73.8:8180/oauth2/authorization/gor',
  // [GoR-SSO] RP-initiated (single) logout — browser-facing WRAPPER endpoint (:8000).
  ssoLogoutUrl: 'http://10.10.73.8:8000/oauth2/logout',
  // [GoR-SSO] Where the wrapper bounces the browser after ending the SSO session.
  // [GoR-SSO] MUST be registered on the ikimina-portal client. SPA is served by nginx on :8180.
  postLogoutRedirectUri: 'http://10.10.73.8:8180/login',
  // [GoR-SSO] OIDC client id of this app — REQUIRED by the wrapper on /oauth2/logout
  // [GoR-SSO] whenever post_logout_redirect_uri is supplied.
  ssoClientId: 'ikimina-portal',
};
