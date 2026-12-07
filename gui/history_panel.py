"""Owner-visible, device-local conversation history controls."""
from __future__ import annotations

from pathlib import Path

from PyQt6.QtCore import Qt
from PyQt6.QtGui import QTextCursor
from PyQt6.QtWidgets import (
    QDialog, QFileDialog, QHBoxLayout, QLabel, QLineEdit, QListWidget, QListWidgetItem,
    QMessageBox, QPushButton, QTextEdit, QVBoxLayout,
)

from gui.style import hud_font, px_font
from gui.theme import C
from memory.conversation_history import (
    clear_history, delete_conversation, export_history, import_history,
    list_conversations, list_turns, search_history,
)


class HistoryPanel(QDialog):
    def __init__(self, parent=None):
        super().__init__(parent)
        self.setWindowTitle("Conversation History")
        self.setModal(True)
        self.resize(860, 620)
        self.setMinimumSize(680, 460)
        self._selected = ""
        self.setStyleSheet(f"QDialog {{ background:{C.BG}; color:{C.TEXT}; }}")
        outer = QVBoxLayout(self)
        outer.setContentsMargins(18, 16, 18, 14)
        outer.setSpacing(9)
        header = QLabel("CONVERSATION HISTORY")
        header.setFont(hud_font(13))
        header.setStyleSheet(f"color:{C.PRI};")
        outer.addWidget(header)
        note = QLabel("Completed text turns only. Audio, screenshots, prompts, and tool arguments are not archived.")
        note.setWordWrap(True)
        note.setFont(hud_font(8))
        note.setStyleSheet(f"color:{C.TEXT_MED};")
        outer.addWidget(note)
        self._search = QLineEdit()
        self._search.setPlaceholderText("Search saved conversation text…")
        self._search.setStyleSheet(f"background:{C.PANEL}; color:{C.TEXT}; border:1px solid {C.BORDER}; padding:7px;")
        self._search.textChanged.connect(lambda _text: self.refresh())
        outer.addWidget(self._search)
        body = QHBoxLayout()
        body.setSpacing(10)
        self._conversations = QListWidget()
        self._conversations.setMinimumWidth(250)
        self._conversations.currentItemChanged.connect(self._select)
        self._conversations.setStyleSheet(f"background:{C.PANEL}; color:{C.TEXT}; border:1px solid {C.BORDER};")
        self._transcript = QTextEdit()
        self._transcript.setReadOnly(True)
        self._transcript.setStyleSheet(f"background:{C.PANEL}; color:{C.TEXT}; border:1px solid {C.BORDER}; padding:8px;")
        body.addWidget(self._conversations, 1)
        body.addWidget(self._transcript, 2)
        outer.addLayout(body, 1)
        buttons = QHBoxLayout()
        self._delete = QPushButton("DELETE CONVERSATION")
        self._delete.clicked.connect(self._delete_selected)
        buttons.addWidget(self._delete)
        export_btn = QPushButton("EXPORT")
        export_btn.clicked.connect(self._export)
        buttons.addWidget(export_btn)
        import_btn = QPushButton("IMPORT")
        import_btn.clicked.connect(self._import)
        buttons.addWidget(import_btn)
        clear_btn = QPushButton("CLEAR ALL")
        clear_btn.clicked.connect(self._clear_all)
        buttons.addWidget(clear_btn)
        buttons.addStretch()
        close = QPushButton("CLOSE")
        close.clicked.connect(self.accept)
        buttons.addWidget(close)
        for button in (self._delete, export_btn, import_btn, clear_btn, close):
            button.setFixedHeight(32)
            button.setFont(px_font(10))
        outer.addLayout(buttons)
        self.refresh()

    def refresh(self, select: str = ""):
        self._conversations.blockSignals(True)
        self._conversations.clear()
        selected_item = None
        rows = list_conversations()
        query = self._search.text().strip() if hasattr(self, "_search") else ""
        matches = search_history(query, limit=500) if query else []
        match_ids = {row["conversation_id"] for row in matches}
        if query:
            rows = [row for row in rows if row["conversation_id"] in match_ids]
        for row in rows:
            preview = row.get("preview") or "(no user text)"
            updated = str(row.get("updated") or "")[:16].replace("T", " ")
            item = QListWidgetItem(f"{preview[:90]}\n{updated} · {row['message_count']} turns")
            item.setData(Qt.ItemDataRole.UserRole, row["conversation_id"])
            self._conversations.addItem(item)
            if row["conversation_id"] == (select or self._selected):
                selected_item = item
        self._conversations.blockSignals(False)
        if selected_item is not None:
            self._conversations.setCurrentItem(selected_item)
        else:
            self._selected = ""
            self._transcript.clear()
            self._delete.setEnabled(False)
        if not rows:
            self._transcript.setPlainText("No saved conversations yet.")

    def _select(self, current, _previous):
        self._selected = str(current.data(Qt.ItemDataRole.UserRole) or "") if current else ""
        self._delete.setEnabled(bool(self._selected))
        if not self._selected:
            self._transcript.clear()
            return
        turns = list_turns(conversation_id=self._selected, limit=1000)
        self._transcript.setPlainText("\n\n".join(
            f"{row['role'].upper()}  ·  {row.get('timestamp', '')}\n{row['text']}"
            for row in turns))
        self._transcript.moveCursor(QTextCursor.MoveOperation.End)

    def _delete_selected(self):
        if not self._selected:
            return
        answer = QMessageBox.question(
            self, "Delete conversation", "Permanently delete this local conversation?",
            QMessageBox.StandardButton.Yes | QMessageBox.StandardButton.No,
            QMessageBox.StandardButton.No)
        if answer == QMessageBox.StandardButton.Yes:
            delete_conversation(self._selected)
            self._selected = ""
            self.refresh()

    def _clear_all(self):
        answer = QMessageBox.question(
            self, "Clear history", "Permanently clear all local conversation history?",
            QMessageBox.StandardButton.Yes | QMessageBox.StandardButton.No,
            QMessageBox.StandardButton.No)
        if answer == QMessageBox.StandardButton.Yes:
            clear_history()
            self._selected = ""
            self.refresh()

    def _export(self):
        path, _ = QFileDialog.getSaveFileName(
            self, "Export conversation history", "thozha-history.json", "JSON (*.json)")
        if not path:
            return
        try:
            export_history(path)
            QMessageBox.information(self, "History exported", "Conversation history was exported.")
        except Exception as exc:
            QMessageBox.warning(self, "Export failed", f"History could not be exported ({type(exc).__name__}).")

    def _import(self):
        path, _ = QFileDialog.getOpenFileName(self, "Import conversation history", "", "JSON (*.json)")
        if not path:
            return
        answer = QMessageBox.question(
            self, "Import history", "Merge imported conversations with the current history?\n\n"
            "Choose No to replace the current history.",
            QMessageBox.StandardButton.Yes | QMessageBox.StandardButton.No | QMessageBox.StandardButton.Cancel,
            QMessageBox.StandardButton.Yes)
        if answer == QMessageBox.StandardButton.Cancel:
            return
        try:
            imported = import_history(Path(path).read_bytes(),
                                      merge=answer == QMessageBox.StandardButton.Yes)
            self._selected = ""
            self.refresh()
            QMessageBox.information(self, "History imported", f"Imported {imported} messages.")
        except Exception as exc:
            QMessageBox.warning(self, "Import failed", f"History could not be imported ({type(exc).__name__}).")
