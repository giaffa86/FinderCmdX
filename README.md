# FinderCmdX 1.0.1

FinderCmdX aggiunge il taglia e incolla di file e cartelle al Finder del Mac.

## Requisiti

Questa build richiede un Mac con chip Apple (arm64) e macOS 27.2 o successivo. È firmata localmente con una firma ad hoc e non è notarizzata da Apple. Un Mac che riceve lo ZIP via browser, chat o email potrebbe bloccarne l'apertura. La distribuzione su altri Mac non è stata verificata.

## Novità

L’icona dell’app è una cartella azzurra con una X bianca a forma di forbici.

## Primo avvio

1. Estrai lo ZIP e apri `FinderCmdX.app`. Cerca le forbici nella barra dei menu.
2. Quando macOS chiede il permesso di Accessibilità, apri le Impostazioni di Sistema e attiva **FinderCmdX**. Se serve, usa **Apri impostazioni Accessibilità** dal menu delle forbici. Su alcune versioni di macOS l'elenco si trova in **Privacy e sicurezza → Controllo del dispositivo e accesso ai dati**.
3. Controlla che il menu delle forbici mostri **Attivo nel Finder**.

## Uso

- Seleziona un file o una cartella nel Finder e premi **⌘X**. Le forbici diventano arancioni e cerchiate quando i file sono pronti per lo spostamento.
- Apri la cartella di destinazione e premi **⌘V**. Il Finder esegue lo spostamento e gestisce gli eventuali conflitti di nome.
- Usa **⌘C → ⌘V** per copiare normalmente. Una nuova copia annulla lo spostamento in attesa.

FinderCmdX funziona mentre è aperto. Per chiuderlo, scegli **Esci da FinderCmdX** dal menu delle forbici.

## Dopo un aggiornamento

La firma locale cambia quando l'app viene ricompilata. Se la nuova versione resta in attesa del permesso, rimuovi la vecchia voce **FinderCmdX** dall'elenco di Accessibilità, aggiungi l'app aggiornata e riattivala.

## Compilazione dai sorgenti

Su un Mac Apple Silicon con i Command Line Tools di Xcode e SDK macOS 27.2 o successivo, esegui `./build.sh`. L’app firmata localmente viene creata in `build/FinderCmdX.app`.
