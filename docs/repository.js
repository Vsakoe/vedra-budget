export function repositoryFromPagesUrl(scriptUrl) {
  const site = new URL('.', scriptUrl);
  const owner = /^([a-z0-9-]+)\.github\.io$/i.exec(site.hostname)?.[1];
  const path = /^\/([a-z0-9._-]+)\/$/i.exec(site.pathname)?.[1];
  if (!owner || (site.pathname !== '/' && !path)) return null;
  return `${owner}/${path ?? site.hostname}`;
}
