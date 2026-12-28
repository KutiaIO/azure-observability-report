// Counts page views with Umami, on a server of Kutia: no cookies and no personal data.
// It does nothing until the ID of this website is filled in. The tool and its reports never load this file.
{
  const id = '';
  if (id) {
    const script = document.createElement('script');
    script.src = 'https://analytics.kutia.io/script.js';
    script.dataset.websiteId = id;
    script.dataset.domains = 'kutiaio.github.io';
    document.head.append(script);
  }
}
