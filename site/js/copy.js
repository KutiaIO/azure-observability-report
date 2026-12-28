// Adds a Copy button to every code block. The page works without this script.
{
  const text = document.documentElement.lang === 'pt-BR'
    ? { copy: 'Copiar', copied: 'Copiado', failed: 'Falhou', done: 'Código copiado', error: 'Não foi possível copiar o código' }
    : { copy: 'Copy', copied: 'Copied', failed: 'Failed', done: 'Code copied', error: 'The code could not be copied' };
  const status = document.createElement('span');
  status.className = 'sr';
  status.setAttribute('role', 'status');
  document.body.append(status);

  for (const block of document.querySelectorAll('.code')) {
    const button = document.createElement('button');
    button.type = 'button';
    button.className = 'copy';
    button.textContent = text.copy;
    let timer;
    button.addEventListener('click', async () => {
      let message = text.copied;
      try {
        await navigator.clipboard.writeText(block.querySelector('code').textContent.trim());
      } catch {
        message = text.failed;
      }
      clearTimeout(timer);
      button.textContent = message;
      status.textContent = message === text.copied ? text.done : text.error;
      timer = setTimeout(() => {
        button.textContent = text.copy;
        status.textContent = '';
      }, 2000);
    });
    block.append(button);
  }
}
