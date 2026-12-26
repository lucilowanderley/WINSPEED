# ⚡ WINSPEED

**Otimizador do Windows 10 e 11 em português do Brasil**, com interface moderna (tema escuro e claro) e tudo em um único script PowerShell.

Instale dezenas de programas de uma vez, aplique ajustes de desempenho e privacidade, remova bloatware, limpe o disco, controle a inicialização, o Windows Update, o DNS e o plano de energia, sem precisar abrir sites ou mexer no Registro.

> Inspirado no [WinUtil](https://github.com/ChrisTitusTech/winutil), de Chris Titus Tech, refeito do zero em PT-BR com novas funções.

![Tela inicial do WINSPEED](docs/capturas/inicio.png)

| | |
|---|---|
| ![Instalar apps](docs/capturas/apps.png) | ![Ajustes](docs/capturas/ajustes.png) |
| ![Limpeza](docs/capturas/limpeza.png) | ![Tema claro](docs/capturas/inicio-claro.png) |

## Como usar

Abra o **PowerShell como administrador** (clique com o botão direito no menu Iniciar → *Terminal (Administrador)*) e cole:

```powershell
irm "https://raw.githubusercontent.com/lucilowanderley/WINSPEED/main/winspeed.ps1" | iex
```

Se o PowerShell não estiver como administrador, o WINSPEED pede a permissão e se reabre sozinho.

### Abrir conferindo a integridade (recomendado)

```powershell
irm "https://raw.githubusercontent.com/lucilowanderley/WINSPEED/main/index.ps1" | iex
```

O iniciador baixa o `winspeed.ps1` da [release mais nova](https://github.com/lucilowanderley/WINSPEED/releases/latest), confere o **SHA-256** publicado junto e só então abre como administrador. Na próxima vez, reaproveita o arquivo baixado se ele ainda for o mais novo (fica em `%LOCALAPPDATA%\WINSPEED\download`). Para ver o que ele faria sem baixar nada: `$env:WS_SIMULAR=1` antes do comando.

## O que ele faz

| Tela | Funções |
|---|---|
| **Início** | **Check-up de saúde** com nota de 0 a 100 (RAM, tempo ligado, espaço em disco, temporários, inicialização, antivírus, firewall, drivers, reinício pendente e privacidade) e botão para resolver cada ponto, resumo do PC e **otimização rápida com um clique** |
| **Instalar apps** | 269 programas em 10 categorias, com pesquisa, filtros, detecção dos já instalados, instalar, desinstalar e atualizar tudo (WinGet ou Chocolatey) |
| **Ajustes** | 74 ajustes em 7 grupos (essenciais, privacidade, desempenho e jogos, memória, discos, janelas e menus, avançados), perfis prontos (Recomendado, Mínimo, Jogos, Privacidade, Avançado) e opção de desfazer |
| **Personalizar** | 29 preferências aplicadas na hora: tema escuro, extensões de arquivos, barra de tarefas, segundos no relógio, aceleração do mouse, Bing no Iniciar, MPO e mais |
| **Remover bloatware** | 34 apps nativos (Copilot, Xbox, Notícias, Clima, Teams...) com status de instalado e opção de reinstalar |
| **Limpeza** | 18 tipos de arquivos com o tamanho calculado antes de apagar: temporários, lixeira, cache do Windows Update, miniaturas, shaders de jogos, cache de navegadores, Windows.old, WinSxS |
| **Inicialização** | Liga e desliga os programas que abrem com o Windows (mesmo método do Gerenciador de Tarefas) |
| **Segurança** | **Análise do svchost** em busca de malware: processos falsos ou com nome parecido, pasta, assinatura e origem de cada svchost, DLL de cada serviço e DLLs carregadas. Só lê, com relatório e pesquisa no VirusTotal pelo SHA-256. **Exclusões do Windows Defender**: ver, adicionar e remover pastas, arquivos, programas e tipos de arquivo, com alerta nas exclusões arriscadas (o WINSPEED nunca cria exclusões sozinho) |
| **Recursos e reparos** | SFC/DISM/chkdsk, reparo do Windows Update, redefinição de rede, WinGet, OpenSSH, Autologon, O&O ShutUp10++, relatório da bateria, recursos opcionais (.NET, WSL, Hyper-V, Sandbox...) e painéis clássicos |
| **Atualizações** | Windows Update no modo padrão, recomendado (segurança em dia, recursos adiados) ou desativado |
| **Drivers** | Dispositivos com problema (driver ausente, erro 43...), atualizações de drivers pelo Windows Update com instalação seletiva, lista de drivers instalados com alerta de versões antigas, backup e restauração dos drivers (para depois de formatar) e atalhos para NVIDIA, AMD, Intel, Snappy Driver e DDU |
| **Hardware** | Saúde dos discos pelo SMART (estado, temperatura, vida útil do SSD, horas ligado, erros), verificação de erros com chkdsk, **teste de memória** do Windows com o último resultado, e detalhes do processador, memória (pentes, velocidade, XMP), placa-mãe/BIOS (UEFI, Secure Boot, TPM), placa de vídeo e bateria |
| **Rede e energia** | **Otimização da placa de rede** (TCP/IP, buffers, offload, sem economia de energia, opção de baixa latência para jogos, com desfazer), troca de DNS com DoH (Cloudflare, Google, Quad9, AdGuard...), teste de velocidade dos DNS, ferramentas de rede e planos de energia (inclui Desempenho Máximo) |
| **ISO personalizada** | Cria um instalador do Windows 10/11 a partir da ISO oficial: só a edição escolhida, sem exigência de TPM/Secure Boot/CPU, conta local, sem bloatware, sem telemetria e anúncios, padrão brasileiro (ABNT2, horário de Brasília), sem BitLocker automático, sem OneDrive, drivers deste PC incluídos. Gera arquivo **ISO** ou grava direto no **pendrive** |
| **Configurações** | Tema, gerenciador de pacotes, exportar/importar seleções e execução automática |

### Novidades em relação ao WinUtil

- Interface 100% em português do Brasil, com menu lateral, cartões, tema claro/escuro e barra de progresso
- Tela inicial com informações do computador e otimização rápida
- **Limpeza de disco** com cálculo do espaço antes de apagar
- **Gerenciador de inicialização**
- **Central de drivers**: problemas, atualizações, backup e restauração
- **Botão Reiniciar** sempre à mão (reiniciar, abrir a BIOS/UEFI, opções avançadas de inicialização ou desligar), com aviso quando há reinício pendente
- 17 ajustes extras de **privacidade** e **jogos** (Game DVR, otimizações de tela cheia, prioridade de GPU/CPU para jogos, HAGS, ID de publicidade, anúncios da tela de bloqueio, Recall, Copilot, IA do Chrome, Edge, Firefox e Brave...)
- Teste de velocidade dos servidores DNS, com escolha automática do mais rápido
- Apps populares no Brasil: Firefox em português, Spotify, Deezer, Opera GX, CapCut, Canva, League of Legends (BR), Valorant (BR), Java (exigido por bancos e governo) e outros
- Relógio sincronizado com os servidores do **NTP.br**
- Relatório do sistema e da bateria
- Selos de "instalado" em apps e bloatware

## Automação

Exporte suas escolhas em **Configurações → Backup das seleções** e aplique em outro PC sem abrir a interface:

```powershell
& ([ScriptBlock]::Create((irm "https://raw.githubusercontent.com/lucilowanderley/WINSPEED/main/winspeed.ps1"))) -Config C:\caminho\winspeed.json -Run
```

Sem `-Run`, a interface abre com as seleções do arquivo já marcadas.

## Segurança

- Todo ajuste guarda o valor original e pode ser desfeito.
- O perfil Recomendado e a otimização rápida criam um ponto de restauração antes de mudar qualquer coisa.
- Ajustes que removem componentes do Windows ficam no grupo **Avançados** e pedem confirmação.
- Cada versão publicada tem o SHA-256 na release, e o iniciador `index.ps1` se recusa a abrir um arquivo que não confere.
- Tudo o que é feito aparece no registro (botão *Mostrar registro*) e é salvo em `%LOCALAPPDATA%\WINSPEED\logs`.

## Desenvolvimento

O `winspeed.ps1` é **gerado**, não edite ele diretamente.

```
src/start.ps1        elevação, parâmetros e estado compartilhado
src/functions/       lógica (ajustes, apps, sistema, limpeza, seleção)
src/ui/              tema, componentes e telas
src/main.ps1         ponto de entrada
config/*.json        catálogos: apps, ajustes, personalizações, recursos, bloatware, DNS, perfis
xaml/MainWindow.xaml janela principal (WPF)
Compile.ps1          junta tudo em winspeed.ps1
tools/               testes (configuração e interface)
```

```powershell
./tools/Test-Config.ps1   # valida os catálogos e os scripts (qualquer sistema)
./Compile.ps1             # gera winspeed.ps1
./Compile.ps1 -Run        # gera e executa (Windows)
```

O script gerado é 100% ASCII: os acentos viram escapes automaticamente, então ele funciona tanto via `irm | iex` quanto salvo em arquivo no Windows PowerShell 5.1. O GitHub Actions valida as configurações, confere se o `winspeed.ps1` está atualizado e abre a interface num Windows real para gerar capturas de tela de todas as telas.

### Adicionando um app

Inclua uma entrada em `config/apps.json`:

```json
"meuapp": {
  "name": "Meu App",
  "category": "Utilitários",
  "description": "O que ele faz, em uma frase.",
  "winget": "Empresa.MeuApp",
  "choco": "meuapp",
  "link": "https://exemplo.com",
  "foss": false
}
```

## Licença

MIT. Partes do catálogo e dos ajustes vêm do [WinUtil](https://github.com/ChrisTitusTech/winutil) (MIT, © CT Tech Group LLC). Veja [LICENSE](LICENSE).
