// Controladora Smart: lâmpadas Smart Life / Tuya na DankBar.
// Backend: controladora/servico.py (JSON por linha via stdin/stdout), mantido aberto pelo plugin.
import QtQuick
import Quickshell
import Quickshell.Io
import qs.Common
import qs.Widgets
import qs.Modules.Plugins

PluginComponent {
    id: root
    pluginId: "controladoraSmart"

    readonly property string projeto: pluginData.projeto || (Quickshell.env("HOME") + "/Projetos/controladora-smart")
    readonly property var paleta: ["#ff0000", "#ff6a00", "#ffd000", "#3cff00", "#00ffd5", "#0066ff", "#8a00ff", "#ff00b3"]

    // ── Estado ───────────────────────────────────────────────────────
    property var lampadas: []          // [{id, nome}]
    property var interruptores: []     // [{id, nome}]
    property var canaisInterruptor: ({}) // id -> [{dp, nome, ligada}]
    property string atualId: ""        // lâmpada de referência (a que o painel mostra)
    property bool todas: false         // true: os comandos de cor/branco/liga vão para todas as lâmpadas
    property bool conectado: false
    property bool carregando: true
    property string erro: ""

    property bool ligada: false
    property string modo: "cor"        // "cor" | "branco"
    property real matiz: 0.08          // 0..1
    property real saturacao: 1.0       // 0..1
    property int brilho: 100           // 1..100
    property int temperatura: 50       // 0..100
    property bool arrastando: false

    readonly property string corHex: Qt.hsva(matiz, saturacao, 1, 1).toString()
    readonly property var alvos: todas ? lampadas.map(l => l.id) : (atualId ? [atualId] : [])
    readonly property string nomeAtual: {
        if (todas) return "Todas as lâmpadas";
        for (var i = 0; i < lampadas.length; i++)
            if (lampadas[i].id === atualId) return lampadas[i].nome;
        return "";
    }

    // ── Comunicação com o serviço ────────────────────────────────────
    function enviar(pedido) {
        if (!servico.running) return;
        servico.write(JSON.stringify(pedido) + "\n");
    }

    function pedirEstado() {
        if (atualId) enviar({ cmd: "estado", id: atualId });
    }

    // Lâmpada atual + todos os interruptores
    function pedirTudo() {
        pedirEstado();
        for (var i = 0; i < interruptores.length; i++)
            enviar({ cmd: "estado", id: interruptores[i].id });
    }

    function nomeDispositivo(id) {
        var todos = lampadas.concat(interruptores);
        for (var i = 0; i < todos.length; i++)
            if (todos[i].id === id) return todos[i].nome;
        return "";
    }

    function definirCanal(id, dp, valor) {
        var canais = (canaisInterruptor[id] || []).map(c => c.dp === dp ? Object.assign({}, c, { ligada: valor }) : c);
        var mapa = Object.assign({}, canaisInterruptor);
        mapa[id] = canais;
        canaisInterruptor = mapa;
        enviar({ cmd: "ligar", id: id, ligada: valor, canal: dp });
    }

    function aplicarModo() {
        var ids = alvos;
        for (var i = 0; i < ids.length; i++) {
            if (modo === "cor")
                enviar({ cmd: "cor", id: ids[i], cor: corHex, brilho: brilho });
            else
                enviar({ cmd: "branco", id: ids[i], brilho: brilho, temperatura: temperatura });
        }
        if (ids.length) ligada = true;
    }

    function definirLigada(valor) {
        ligada = valor;
        var ids = alvos;
        for (var i = 0; i < ids.length; i++)
            enviar({ cmd: "ligar", id: ids[i], ligada: valor });
    }

    function escolherTodas() {
        todas = true;
        pedirEstado();
    }

    function escolherLampada(id) {
        todas = false;
        atualId = id;
        PluginService.savePluginData(pluginId, "ultimaLampada", id);
        pedirEstado();
    }

    function receber(linha) {
        var msg;
        try { msg = JSON.parse(linha); } catch (e) { return; }
        if (msg.tipo === "lampadas") {
            lampadas = msg.lista.filter(l => l.tipo !== "interruptor");
            interruptores = msg.lista.filter(l => l.tipo === "interruptor");
            carregando = false;
            var ultima = pluginData.ultimaLampada || "";
            var existe = lampadas.some(l => l.id === ultima);
            atualId = existe ? ultima : (lampadas.length ? lampadas[0].id : "");
            if (!lampadas.length && !interruptores.length) erro = "Nenhuma lâmpada configurada (veja o README).";
            pedirTudo();
        } else if (msg.tipo === "estado" && interruptores.some(l => l.id === msg.id)) {
            erro = "";
            var mapa = Object.assign({}, canaisInterruptor);
            mapa[msg.id] = msg.estado.canais;
            canaisInterruptor = mapa;
        } else if (msg.tipo === "erro" && interruptores.some(l => l.id === msg.id)) {
            erro = nomeDispositivo(msg.id) + ": " + msg.mensagem;
        } else if (msg.tipo === "estado" && msg.id === atualId) {
            erro = "";
            if (arrastando) return;
            var e = msg.estado;
            ligada = e.ligada;
            modo = e.modo;
            if (e.cor) {
                var c = Qt.color(e.cor);
                if (c.hsvHue >= 0) matiz = c.hsvHue;
                saturacao = c.hsvSaturation;
            }
            if (e.brilho !== null && e.brilho !== undefined) brilho = e.brilho;
            if (e.temperatura !== null && e.temperatura !== undefined) temperatura = e.temperatura;
        } else if (msg.tipo === "erro" && (!msg.id || msg.id === atualId || (todas && lampadas.some(l => l.id === msg.id)))) {
            erro = (todas && msg.id ? nomeDispositivo(msg.id) + ": " : "") + msg.mensagem;
        }
    }

    Process {
        id: servico
        command: ["sh", "-c", "cd \"$1\" && exec .venv/bin/python -m controladora.servico", "sh", root.projeto]
        running: true
        stdinEnabled: true
        stdout: SplitParser { onRead: linha => root.receber(linha) }
        stderr: SplitParser { onRead: linha => console.warn("controladoraSmart:", linha) }
        onRunningChanged: {
            root.conectado = running;
            if (running) root.enviar({ cmd: "listar" });
        }
        onExited: exitCode => {
            root.erro = "Serviço da controladora parou (código " + exitCode + "). Reiniciando...";
            reinicio.start();
        }
    }

    Timer {
        id: reinicio
        interval: 3000
        onTriggered: servico.running = true
    }

    // Atualiza o estado de tempos em tempos (a lâmpada pode ser mudada pelo app do celular)
    Timer {
        interval: 30000
        running: true
        repeat: true
        onTriggered: root.pedirTudo()
    }

    // Agrupa os valores enquanto um controle é arrastado
    Timer {
        id: envioAdiado
        interval: 90
        onTriggered: root.aplicarModo()
    }

    function mudouControle() {
        if (!envioAdiado.running) envioAdiado.start();
    }

    // ── Ícone: dois círculos unidos por um pescoço fino ─────────────
    component IconeForma: Canvas {
        id: icone
        property color cor: Theme.primary
        // Área útil do desenho no espaço 64x64
        readonly property real escala: height / 35
        width: height * 57.5 / 35
        onCorChanged: requestPaint()
        onHeightChanged: requestPaint()
        onPaint: {
            var ctx = getContext("2d");
            ctx.reset();
            ctx.fillStyle = cor;
            ctx.scale(escala, escala);
            ctx.translate(-4.5, -14.5);
            ctx.beginPath(); ctx.arc(22, 32, 17.5, 0, 2 * Math.PI); ctx.fill();
            ctx.beginPath(); ctx.arc(53, 32, 9, 0, 2 * Math.PI); ctx.fill();
            ctx.beginPath();
            ctx.moveTo(36.335, 21.962);
            ctx.bezierCurveTo(40.924, 28.515, 41.039, 33.391, 45.628, 26.838);
            ctx.lineTo(45.628, 37.162);
            ctx.bezierCurveTo(41.039, 30.609, 40.924, 35.485, 36.335, 42.038);
            ctx.closePath();
            ctx.fill();
        }
    }

    // ── Barra com trilho em degradê (matiz, saturação, temperatura) ──
    component BarraGradiente: Item {
        id: barra
        property real valor: 0               // 0..1
        property Gradient trilho
        signal alterado(real valor)
        readonly property real tamanhoAlca: 18
        width: parent.width
        height: 26

        Rectangle {
            anchors.verticalCenter: parent.verticalCenter
            width: parent.width
            height: 10
            radius: 0
            gradient: barra.trilho
            border.width: 1
            border.color: Theme.primary
        }
        Rectangle {
            width: barra.tamanhoAlca
            height: barra.tamanhoAlca
            radius: 0
            anchors.verticalCenter: parent.verticalCenter
            x: barra.valor * (barra.width - barra.tamanhoAlca)
            color: area.pressed || area.containsMouse ? Theme.primary : Theme.surfaceText
            border.color: Theme.surfaceContainer
            border.width: 2
        }
        MouseArea {
            id: area
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            function mover(x) {
                var v = (x - barra.tamanhoAlca / 2) / (barra.width - barra.tamanhoAlca);
                barra.alterado(Math.max(0, Math.min(1, v)));
            }
            onPressed: mouse => { root.arrastando = true; mover(mouse.x); }
            onPositionChanged: mouse => { if (pressed) mover(mouse.x); }
            onReleased: root.arrastando = false
        }
    }


    // ── Estilo LCD: tudo em traços da cor principal sobre o fundo escuro ──
    readonly property string mono: Theme.monoFontFamily

    // Botão retangular: contorno fino; ativo = preenchido
    component BotaoLCD: Rectangle {
        id: botao
        property string texto: ""
        property string icone: ""
        property bool ativo: false
        signal clicado()
        height: 36
        radius: 0
        color: ativo ? Theme.primary : (areaBotao.containsMouse ? Theme.withAlpha(Theme.primary, 0.18) : "transparent")
        border.width: 1
        border.color: Theme.primary

        Row {
            anchors.centerIn: parent
            spacing: Theme.spacingXS
            DankIcon {
                visible: botao.icone !== ""
                anchors.verticalCenter: parent.verticalCenter
                name: botao.icone
                size: Theme.iconSizeSmall
                color: botao.ativo ? Theme.primaryText : Theme.primary
            }
            Text {
                visible: botao.texto !== ""
                anchors.verticalCenter: parent.verticalCenter
                width: Math.min(implicitWidth, botao.width - 16 - (botao.icone !== "" ? Theme.iconSizeSmall + Theme.spacingXS : 0))
                text: botao.texto.toUpperCase()
                color: botao.ativo ? Theme.primaryText : Theme.primary
                font.family: root.mono
                font.pixelSize: Theme.fontSizeSmall
                font.weight: Font.Bold
                font.letterSpacing: 1
                elide: Text.ElideRight
            }
        }
        MouseArea {
            id: areaBotao
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: botao.clicado()
        }
    }

    // Rótulo de seção: quadradinho + texto em caixa alta
    component Rotulo: Row {
        id: rotulo
        property string texto: ""
        property string valor: ""
        spacing: 6
        height: 16
        Rectangle {
            width: 5
            height: 5
            anchors.verticalCenter: parent.verticalCenter
            color: Theme.primary
        }
        Text {
            anchors.verticalCenter: parent.verticalCenter
            text: rotulo.texto.toUpperCase() + (rotulo.valor !== "" ? "  " + rotulo.valor : "")
            color: Theme.primary
            font.family: root.mono
            font.pixelSize: Theme.fontSizeSmall - 1
            font.weight: Font.Bold
            font.letterSpacing: 1.2
        }
    }

    // Linha tracejada
    component Tracejado: Row {
        spacing: 4
        height: 2
        Repeater {
            model: Math.max(0, Math.floor((parent.width + 4) / 10))
            Rectangle { width: 6; height: 2; color: Theme.primary; opacity: 0.7 }
        }
    }

    // Barra com preenchimento hachurado (listras diagonais)
    component BarraHachurada: Item {
        id: hach
        property real valor: 0               // 0..1
        signal alterado(real valor)
        width: parent.width
        height: 26

        Rectangle {
            anchors.fill: parent
            color: "transparent"
            border.width: 1
            border.color: Theme.primary
        }
        Canvas {
            x: 3
            y: 3
            width: Math.max(0, (hach.width - 6) * hach.valor)
            height: hach.height - 6
            property color cor: Theme.primary
            onCorChanged: requestPaint()
            onWidthChanged: requestPaint()
            onPaint: {
                var ctx = getContext("2d");
                ctx.reset();
                ctx.strokeStyle = cor;
                // Faixas grossas a 45°, como a barra de aviso da referência
                ctx.lineWidth = 6;
                for (var x = -height; x < width + height; x += 18) {
                    ctx.beginPath();
                    ctx.moveTo(x, 0);
                    ctx.lineTo(x + height, height);
                    ctx.stroke();
                }
            }
        }
        MouseArea {
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            function mover(x) { hach.alterado(Math.max(0, Math.min(1, (x - 3) / (hach.width - 6)))); }
            onPressed: mouse => { root.arrastando = true; mover(mouse.x); }
            onPositionChanged: mouse => { if (pressed) mover(mouse.x); }
            onReleased: root.arrastando = false
        }
    }

    // Faixa de ícones do topo: elipses hachuradas, estrelas e um globo
    component FaixaIcones: Canvas {
        property color cor: Theme.primary
        width: parent.width
        height: 54
        onCorChanged: requestPaint()
        onWidthChanged: requestPaint()
        onPaint: {
            var ctx = getContext("2d");
            ctx.reset();
            ctx.strokeStyle = cor;
            ctx.fillStyle = cor;
            ctx.lineWidth = 1.5;
            var cy = height / 2;

            function elipse(cx, rx, ry) {
                ctx.beginPath();
                ctx.ellipse(cx - rx, cy - ry, rx * 2, ry * 2);
            }
            // Estrela de oito setas
            function estrela(ex, R) {
                var haste = R * 0.10, ponta = R * 0.22, base = R * 0.64;
                ctx.save();
                ctx.translate(ex, cy);
                for (var n = 0; n < 8; n++) {
                    ctx.save();
                    ctx.rotate(n * Math.PI / 4);
                    ctx.beginPath();
                    ctx.moveTo(0, -haste);
                    ctx.lineTo(base, -haste);
                    ctx.lineTo(base, -ponta);
                    ctx.lineTo(R, 0);
                    ctx.lineTo(base, ponta);
                    ctx.lineTo(base, haste);
                    ctx.lineTo(0, haste);
                    ctx.closePath();
                    ctx.fill();
                    ctx.restore();
                }
                ctx.restore();
            }
            estrela(28, 23);
            // Estrelas de quatro pontas (preenchidas, lados côncavos)
            var x0 = width / 2 - 33;
            for (var k = 0; k < 4; k++) {
                var cx = x0 + k * 22;
                var rx = 8, ry = 13;
                ctx.beginPath();
                ctx.moveTo(cx, cy - ry);
                ctx.quadraticCurveTo(cx, cy, cx + rx, cy);
                ctx.quadraticCurveTo(cx, cy, cx, cy + ry);
                ctx.quadraticCurveTo(cx, cy, cx - rx, cy);
                ctx.quadraticCurveTo(cx, cy, cx, cy - ry);
                ctx.closePath();
                ctx.fill();
            }

            // Dois globos sobrepostos desenhados direto em vetor
            var gh = height - 4, k0 = gh / 44;
            var gw = 70 * k0;
            ctx.save();
            ctx.translate(width - gw - 2, 2);
            ctx.scale(k0, k0);
            ctx.strokeStyle = cor;
            ctx.lineJoin = "round";
            ctx.lineCap = "round";
            var R = 19.5;
            function globo(gx, gy) {
                ctx.lineWidth = 1.9;
                ctx.beginPath(); ctx.arc(gx, gy, R, 0, 2 * Math.PI); ctx.stroke();
                ctx.lineWidth = 1.4;
                ctx.beginPath(); ctx.ellipse(gx - 11.5, gy - R, 23, R * 2); ctx.stroke();
                ctx.beginPath();
                ctx.moveTo(gx, gy - R); ctx.lineTo(gx, gy + R);
                ctx.moveTo(gx - R, gy); ctx.lineTo(gx + R, gy);
                ctx.stroke();
                var pars = [[7.6, 5.3], [15.8, 13.3]];
                for (var q = 0; q < pars.length; q++) {
                    var ye = pars[q][0], ym = pars[q][1];
                    var ex = Math.sqrt(R * R - ye * ye), ctrl = 2 * ym - ye;
                    for (var sg = -1; sg <= 1; sg += 2) {
                        ctx.beginPath();
                        ctx.moveTo(gx - ex, gy + sg * ye);
                        ctx.quadraticCurveTo(gx, gy + sg * ctrl, gx + ex, gy + sg * ye);
                        ctx.stroke();
                    }
                }
            }
            globo(21.5, 22);
            globo(48.5, 22);
            ctx.restore();
        }
    }

    // Rodapé: monograma martelo e foice, linha em zigue-zague e seta dentro de uma caixa
    component RodapeLCD: Canvas {
        property color cor: Theme.primary
        width: parent.width
        height: 40
        onCorChanged: requestPaint()
        onWidthChanged: requestPaint()
        onPaint: {
            var ctx = getContext("2d");
            ctx.reset();
            ctx.strokeStyle = cor;
            ctx.fillStyle = cor;
            ctx.lineWidth = 1.5;
            var h = height;
            // Monograma martelo + foice, traçado a partir da imagem de referência (x 158-340, y 103-353).
            // Dois contornos com sentidos opostos: o corpo e o furo do "P".
            var contornos = [
                [183, 103, 193, 105.6, 216, 113.6, 247, 126.7, 262.8, 135, 277.6, 144, 287, 150.7, 298, 159.8, 305.5, 167, 314.2, 177, 319.5, 184, 326.1, 195, 331.3, 206, 334.3, 214, 337.1, 224, 339.4, 237, 340.2, 248, 339.3, 263, 337.3, 272, 335.2, 278, 331.1, 287, 326.3, 294, 320.8, 300, 314.6, 305, 305, 310.3, 296, 313.3, 289, 314.4, 280, 314.5, 269, 313.3, 261, 311.3, 250, 307.2, 243, 303.7, 242.5, 304, 242.1, 305, 242.2, 349, 241.5, 351, 239, 353, 205, 353.2, 202, 352.4, 200.6, 351, 199.9, 348, 199.9, 294, 199.9, 272, 199, 270.8, 191, 264.5, 190.5, 266, 190.2, 317, 189, 318.5, 187, 319.4, 162, 319.5, 159, 317.9, 157.9, 315, 158, 232, 158.7, 230, 160, 228.6, 162, 227.9, 165, 228.9, 199, 249.1, 199.9, 248, 199.8, 205, 199, 204.2, 162, 204.2, 160, 203.4, 158.6, 202, 157.9, 200, 157.9, 159, 158.6, 157, 160, 155.5, 163, 154.6, 243, 154.7, 248, 154.7, 249.5, 154, 238, 143.8, 215, 126.7, 201, 117.7, 182.4, 107, 181.3, 105, 181.5, 104],
                [242.3, 271, 256, 276.2, 261, 277.4, 271, 278.2, 280, 276.4, 284, 274.2, 288.6, 270, 291.5, 266, 294.4, 259, 295.4, 255, 296.2, 244, 294.3, 227, 291.4, 216, 287.4, 205, 287, 204.5, 285, 204.2, 243, 204.2, 242.1, 205]
            ];
            var sc = (h - 2) / 250.2;
            ctx.save();
            ctx.translate(2 + ((h - 2) - 182.3 * sc) / 2, 1);
            ctx.scale(sc, sc);
            ctx.translate(-157.9, -103);
            ctx.beginPath();
            for (var c = 0; c < contornos.length; c++) {
                var pts = contornos[c];
                ctx.moveTo(pts[0], pts[1]);
                for (var n = 2; n < pts.length; n += 2) ctx.lineTo(pts[n], pts[n + 1]);
                ctx.closePath();
            }
            ctx.fill();
            ctx.restore();
            // Zigue-zague
            var zx = 50, zw = width - 50 - 50 - 6;
            ctx.strokeRect(zx, 5, zw, h - 10);
            var pts = [0.5, 0.2, 0.7, 0.35, 0.8, 0.3, 0.6, 0.85, 0.4, 0.55, 0.15, 0.5, 0.75, 0.3, 0.65, 0.45];
            ctx.beginPath();
            for (var i = 0; i < pts.length; i++) {
                var px = zx + 3 + (zw - 6) * i / (pts.length - 1);
                var py = 8 + (h - 16) * pts[i];
                if (i === 0) ctx.moveTo(px, py); else ctx.lineTo(px, py);
            }
            ctx.stroke();
            // Seta dentro de caixa
            var ax = width - 46;
            ctx.lineWidth = 3;
            ctx.strokeRect(ax, 1, 46, h - 2);
            ctx.lineWidth = 4;
            ctx.beginPath(); ctx.moveTo(ax + 11, h - 9); ctx.lineTo(ax + 35, 9); ctx.stroke();
            ctx.beginPath(); ctx.moveTo(ax + 15, 9); ctx.lineTo(ax + 35, 9); ctx.lineTo(ax + 35, h - 11); ctx.stroke();
        }
    }

    // ── Pílula na barra ──────────────────────────────────────────────
    pillRightClickAction: () => root.definirLigada(!root.ligada)

    horizontalBarPill: Component {
        StyledRect {
            implicitWidth: forma.width + Theme.spacingM * 2
            height: parent.widgetThickness
            radius: 0
            color: Theme.surfaceContainerHigh
            border.width: 1
            border.color: Theme.withAlpha(Theme.primary, root.ligada ? 0.9 : 0.35)

            IconeForma {
                id: forma
                anchors.centerIn: parent
                height: root.iconSize * 0.62
                opacity: root.ligada ? 1 : 0.4
            }
        }
    }

    verticalBarPill: Component {
        StyledRect {
            width: parent.widgetThickness
            implicitHeight: formaV.height + Theme.spacingM * 2
            radius: 0
            color: Theme.surfaceContainerHigh
            border.width: 1
            border.color: Theme.withAlpha(Theme.primary, root.ligada ? 0.9 : 0.35)

            IconeForma {
                id: formaV
                anchors.centerIn: parent
                height: root.iconSize * 0.45
                opacity: root.ligada ? 1 : 0.4
            }
        }
    }

    // ── Painel ───────────────────────────────────────────────────────
    popoutWidth: 360
    // Cada interruptor acrescenta: título + linha de teclas + espaçamentos
    popoutHeight: 620 + interruptores.length * (36 + 20 + Theme.spacingS + Theme.spacingM) + (interruptores.length ? Theme.spacingM : 0)
    popoutContent: Component {
        PopoutComponent {
            id: popout
            // Cabeçalho próprio (o do PopoutComponent não deixa mudar a cor dos textos)
            closePopout: function () { root.closePopout() }

            // Moldura LCD em volta da janela inteira: borda grossa.
            // PopoutComponent -> Loader -> Column -> contêiner que preenche a janela do DMS.
            Item {
                parent: popout.parent && popout.parent.parent ? popout.parent.parent.parent : null
                anchors.fill: parent
                z: 1000
                Rectangle {
                    anchors.fill: parent
                    color: "transparent"
                    radius: 0
                    border.color: Theme.primary
                    border.width: 3
                }
            }

            Connections {
                target: popout.parentPopout
                ignoreUnknownSignals: true
                function onShouldBeVisibleChanged() {
                    if (popout.parentPopout && popout.parentPopout.shouldBeVisible)
                        root.pedirTudo();
                }
            }

            Column {
                width: parent.width
                spacing: Theme.spacingM

                Item {
                    width: parent.width
                    height: 60

                    Column {
                        anchors.left: parent.left
                        anchors.leftMargin: Theme.spacingS
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: Theme.spacingXS
                        StyledText {
                            text: "Controladora Smart"
                            font.pixelSize: Theme.fontSizeLarge + 4
                            font.weight: Font.Bold
                            color: Theme.primary
                        }
                        StyledText {
                            text: root.nomeAtual
                                ? root.nomeAtual + " · " + (root.ligada ? "ligada · " + root.brilho + "%" : "desligada")
                                : (root.carregando ? "Conectando..." : "")
                            font.pixelSize: Theme.fontSizeMedium
                            color: Theme.primary
                            opacity: 0.85
                        }
                    }

                    Row {
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: Theme.spacingXS
                        DankActionButton {
                            iconName: "refresh"
                            iconColor: Theme.primary
                            buttonSize: 30
                            tooltipText: "Atualizar"
                            onClicked: root.pedirTudo()
                        }
                        DankActionButton {
                            iconName: "close"
                            iconColor: Theme.primary
                            buttonSize: 30
                            tooltipText: "Fechar"
                            onClicked: root.closePopout()
                        }
                    }
                }

                StyledText {
                    width: parent.width
                    visible: root.erro !== ""
                    text: root.erro
                    color: Theme.error
                    wrapMode: Text.WordWrap
                    font.pixelSize: Theme.fontSizeSmall
                }

                FaixaIcones {}

                // Seletor de lâmpada (a última opção, "Todas", comanda todas de uma vez)
                Grid {
                    id: seletor
                    width: parent.width
                    columns: 2
                    spacing: Theme.spacingXS
                    visible: root.lampadas.length > 0
                    readonly property var nomes: root.lampadas.map(l => l.nome).concat(root.lampadas.length > 1 ? ["Todas"] : [])

                    Repeater {
                        model: seletor.nomes
                        BotaoLCD {
                            required property string modelData
                            required property int index
                            width: (seletor.width - seletor.spacing) / 2
                            height: 32
                            texto: modelData
                            ativo: root.todas ? index === root.lampadas.length : (root.lampadas[index] !== undefined && root.lampadas[index].id === root.atualId)
                            onClicado: {
                                if (index === root.lampadas.length) root.escolherTodas();
                                else root.escolherLampada(root.lampadas[index].id);
                            }
                        }
                    }
                }

                // Abas Cor / Branco ocupando a largura inteira, meio a meio
                Row {
                    id: abas
                    width: parent.width
                    spacing: Theme.spacingS
                    visible: root.lampadas.length > 0

                    BotaoLCD {
                        width: 44
                        icone: "power_settings_new"
                        ativo: root.ligada
                        onClicado: root.definirLigada(!root.ligada)
                    }

                    Repeater {
                        model: [{ modo: "cor", texto: "Cor", icone: "palette" }, { modo: "branco", texto: "Branco", icone: "wb_sunny" }]
                        BotaoLCD {
                            required property var modelData
                            width: (abas.width - 44 - abas.spacing * 2) / 2
                            texto: modelData.texto
                            icone: modelData.icone
                            ativo: root.modo === modelData.modo
                            onClicado: {
                                if (root.modo === modelData.modo) return;
                                root.modo = modelData.modo;
                                root.aplicarModo();
                            }
                        }
                    }
                }

                // ── Cor ──
                Column {
                    width: parent.width
                    spacing: Theme.spacingS
                    visible: root.modo === "cor" && root.lampadas.length > 0

                    Row {
                        spacing: (parent.width - 8 * 34) / 7
                        Repeater {
                            model: root.paleta
                            Rectangle {
                                required property string modelData
                                width: 34
                                height: 34
                                radius: 0
                                color: modelData
                                border.width: amostra.containsMouse ? 2 : 1
                                border.color: amostra.containsMouse ? Theme.surfaceText : Theme.primary
                                MouseArea {
                                    id: amostra
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        var c = Qt.color(parent.modelData);
                                        root.matiz = Math.max(0, c.hsvHue);
                                        root.saturacao = c.hsvSaturation;
                                        root.modo = "cor";
                                        root.aplicarModo();
                                    }
                                }
                            }
                        }
                    }

                    Rotulo { texto: "Matiz" }
                    BarraGradiente {
                        valor: root.matiz
                        trilho: Gradient {
                            orientation: Gradient.Horizontal
                            GradientStop { position: 0.0; color: "#ff0000" }
                            GradientStop { position: 0.17; color: "#ffff00" }
                            GradientStop { position: 0.33; color: "#00ff00" }
                            GradientStop { position: 0.5; color: "#00ffff" }
                            GradientStop { position: 0.67; color: "#0000ff" }
                            GradientStop { position: 0.83; color: "#ff00ff" }
                            GradientStop { position: 1.0; color: "#ff0000" }
                        }
                        onAlterado: v => { root.matiz = Math.min(v, 0.999); root.mudouControle(); }
                    }

                    Rotulo { texto: "Saturação" }
                    BarraGradiente {
                        valor: root.saturacao
                        trilho: Gradient {
                            orientation: Gradient.Horizontal
                            GradientStop { position: 0.0; color: "#ffffff" }
                            GradientStop { position: 1.0; color: Qt.hsva(root.matiz, 1, 1, 1) }
                        }
                        onAlterado: v => { root.saturacao = v; root.mudouControle(); }
                    }
                }

                // ── Branco ──
                Column {
                    width: parent.width
                    spacing: Theme.spacingS
                    visible: root.modo === "branco" && root.lampadas.length > 0

                    Rotulo { texto: "Temperatura"; valor: root.temperatura + "%" }
                    BarraGradiente {
                        valor: root.temperatura / 100
                        trilho: Gradient {
                            orientation: Gradient.Horizontal
                            GradientStop { position: 0.0; color: "#ffbe78" }
                            GradientStop { position: 1.0; color: "#c8dcff" }
                        }
                        onAlterado: v => { root.temperatura = Math.round(v * 100); root.mudouControle(); }
                    }
                    Item {
                        width: parent.width
                        height: quente.height
                        StyledText { id: quente; text: "QUENTE"; color: Theme.primary; opacity: 0.7; font.family: root.mono; font.pixelSize: Theme.fontSizeSmall - 2; font.letterSpacing: 1 }
                        StyledText { anchors.right: parent.right; text: "FRIA"; color: Theme.primary; opacity: 0.7; font.family: root.mono; font.pixelSize: Theme.fontSizeSmall - 2; font.letterSpacing: 1 }
                    }
                }

                // ── Intensidade ──
                Column {
                    width: parent.width
                    spacing: Theme.spacingXS
                    visible: root.lampadas.length > 0

                    Rotulo { texto: "Intensidade"; valor: root.brilho + "%" }
                    BarraHachurada {
                        valor: root.brilho / 100
                        onAlterado: v => { root.brilho = Math.max(1, Math.round(v * 100)); root.mudouControle(); }
                    }
                }

                // ── Interruptores: uma tecla por canal ──
                Tracejado {
                    width: parent.width
                    visible: root.interruptores.length > 0
                }

                Repeater {
                    model: root.interruptores
                    Column {
                        id: blocoInterruptor
                        required property var modelData
                        readonly property var canais: root.canaisInterruptor[modelData.id] || []
                        width: parent.width
                        spacing: Theme.spacingS

                        Rotulo {
                            height: 20
                            texto: blocoInterruptor.modelData.nome
                        }

                        Row {
                            id: teclas
                            width: parent.width
                            spacing: Theme.spacingS

                            Repeater {
                                model: blocoInterruptor.canais
                                BotaoLCD {
                                    required property var modelData
                                    width: (teclas.width - teclas.spacing * (blocoInterruptor.canais.length - 1)) / blocoInterruptor.canais.length
                                    texto: modelData.nome
                                    icone: "light"
                                    ativo: modelData.ligada
                                    onClicado: root.definirCanal(blocoInterruptor.modelData.id, modelData.dp, !modelData.ligada)
                                }
                            }
                        }
                    }
                }

                Tracejado { width: parent.width }
                RodapeLCD {}
            }
        }
    }
}
