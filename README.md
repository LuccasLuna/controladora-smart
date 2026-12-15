# Controladora Smart

Widget na **DankBar** (DankMaterialShell) para controlar lâmpadas **Smart Life / Tuya**
pelo Wi-Fi: ligar/desligar, **cor** e **intensidade**. A comunicação é local, direto
com a lâmpada na sua rede, sem nuvem.

- **Clique** no ícone da barra: abre o painel (lâmpada, liga/desliga, cor, branco quente/frio, intensidade).
- **Clique direito**: liga/desliga.
- **Todas**: a última opção do seletor de lâmpadas comanda todas de uma vez (liga/desliga, cor, branco e intensidade).
- O ícone usa a cor principal do tema e fica apagado quando a lâmpada está desligada.

```
DankBar (plugin QML)  --JSON por stdin/stdout-->  controladora/servico.py  --Wi-Fi (Tuya local)-->  lâmpadas
```

## Estrutura

| Caminho | O que é |
|---|---|
| `plugin-dms/controladoraSmart/` | Plugin do DMS (ícone na barra + painel) |
| `controladora/servico.py` | Serviço que o plugin mantém aberto; recebe comandos JSON |
| `controladora/lampada.py` | Comunicação com as lâmpadas (tinytuya) |
| `config.json` | Lâmpadas: nome, id, chave, ip, versão, mac (não versionado) |

## 1. Obter o ID e a chave local das lâmpadas (uma vez só)

1. Crie uma conta em <https://platform.tuya.com> e um *Cloud Project*
   (*Smart Home*; Data Center **Western America**, ou o da sua conta).
2. Em **Devices → Link App Account**, escaneie o QR code com o app Smart Life.
3. Anote **Access ID** e **Access Secret** (aba *Overview*).
4. Na pasta do projeto:

   ```bash
   python3 -m venv .venv && .venv/bin/pip install -r requirements.txt   # só na primeira vez
   .venv/bin/python -m tinytuya wizard
   ```

   Isso cria `devices.json` (o serviço usa só as luzes, ignorando interruptores e tomadas).
   Para fixar IP, versão e MAC, copie `config.exemplo.json` para `config.json` e preencha;
   o `config.json` tem prioridade, mas luzes que só existem no `devices.json` (ex.: lâmpada nova
   depois de rodar o wizard de novo) entram sozinhas. Se o IP mudar, a lâmpada é reencontrada pelo `mac`.

   **Interruptores de parede** só entram pelo `config.json`: adicione `"tipo": "interruptor"`
   e a lista de teclas, ex. `"canais": [{"dp": 1, "nome": "Tecla 1"}, {"dp": 2, "nome": "Tecla 2"}]`
   (`dp` = número do `switch_N` no `mapping` do `devices.json`). Eles aparecem no fim do painel,
   uma tecla por canal. A versão do protocolo pode ser diferente da das lâmpadas (o W602 usa 3.4).

## 2. Instalar o plugin no DMS

```bash
ln -s "$PWD/plugin-dms/controladoraSmart" ~/.config/DankMaterialShell/plugins/controladoraSmart
dms ipc call plugin-scan scan
dms ipc call plugins enable controladoraSmart
```

Depois adicione o widget **Controladora Smart** à barra em *Configurações → DankBar*
(ou inclua `{"id": "controladoraSmart", "enabled": true}` em `rightWidgets` no
`~/.config/DankMaterialShell/settings.json`).

O DMS já inicia com a sessão, e o plugin inicia o serviço Python sozinho
(e o reinicia se ele cair). Não é preciso nada no `config.kdl` do niri.

O plugin procura o projeto em `~/Projetos/controladora-smart`; se mover
a pasta, ajuste `projeto` no topo de `ControladoraSmart.qml`.

Após editar o plugin: `dms ipc call plugins reload controladoraSmart`.

## Testar o serviço sem o DMS

```bash
(echo '{"cmd":"listar"}'; sleep 3) | .venv/bin/python -m controladora.servico
```

Comandos: `listar`, `estado`, `ligar` (`ligada`), `cor` (`cor` `#rrggbb`, `brilho` 1–100),
`branco` (`brilho`, `temperatura` 0–100). Detalhes em `controladora/servico.py`.

## Problemas comuns

| Sintoma | O que fazer |
|---|---|
| "Nenhuma lâmpada configurada" | Faça o passo 1. |
| Wizard mostra "0 local devices discovered" | O firewalld bloqueia os anúncios UDP das lâmpadas. O serviço não depende disso (conecta direto e acha pelo MAC). Para liberar mesmo assim: `sudo firewall-cmd --permanent --add-port=6666-6667/udp --add-port=7000/udp && sudo firewall-cmd --reload` |
| "não encontrada na rede" | A lâmpada precisa estar energizada e na mesma rede do PC. |
| Erro de chave / "decrypt" | A local key muda se a lâmpada for readicionada no app; rode o wizard de novo. |
| Não responde com o app do celular aberto | Algumas lâmpadas aceitam só uma conexão local por vez; feche o Smart Life. |
| Widget não aparece / erro no plugin | `journalctl --user -u dms -f` e procure por `controladoraSmart`. |
