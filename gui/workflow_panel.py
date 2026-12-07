"""Owner review and editing UI for reusable typed workflows."""
from __future__ import annotations

import json

from PyQt6.QtCore import Qt
from PyQt6.QtWidgets import (
    QDialog, QHBoxLayout, QLabel, QLineEdit, QMessageBox, QPushButton,
    QScrollArea, QTextEdit, QVBoxLayout, QWidget,
)

from gui.style import hud_font, px_font
from gui.theme import C
from core.paths import memory_dir
from core.workflows import WorkflowError, WorkflowStore


class WorkflowPanel(QDialog):
    """Shows exact steps; drafts stay disabled until the owner approves them."""

    def __init__(self, parent=None):
        super().__init__(parent)
        self.setWindowTitle("Reviewed Workflows")
        self.setModal(True)
        self.setMinimumSize(620, 500)
        self.resize(720, 680)
        self._store = WorkflowStore(memory_dir() / "workflows.json")
        self.setStyleSheet(f"QDialog {{ background: {C.BG}; color: {C.TEXT}; }}")
        outer = QVBoxLayout(self)
        outer.setContentsMargins(20, 18, 20, 16)
        outer.setSpacing(10)
        title = QLabel("REVIEWED WORKFLOWS")
        title.setFont(hud_font(13))
        title.setStyleSheet(f"color:{C.PRI};")
        outer.addWidget(title)
        intro = QLabel("Every workflow is a disabled draft until you approve its exact typed actions.")
        intro.setWordWrap(True)
        intro.setFont(hud_font(8))
        intro.setStyleSheet(f"color:{C.TEXT_MED};")
        outer.addWidget(intro)
        self._scroll = QScrollArea()
        self._scroll.setWidgetResizable(True)
        self._scroll.setStyleSheet(f"QScrollArea {{ border:1px solid {C.BORDER}; background:{C.PANEL}; }}")
        self._list = QWidget()
        self._rows = QVBoxLayout(self._list)
        self._rows.setContentsMargins(10, 10, 10, 10)
        self._rows.setSpacing(12)
        self._scroll.setWidget(self._list)
        outer.addWidget(self._scroll, 1)
        close = QPushButton("CLOSE")
        close.setFixedHeight(34)
        close.setFont(px_font(11))
        close.clicked.connect(self.accept)
        outer.addWidget(close)
        self.refresh()

    def _clear(self):
        while self._rows.count():
            item = self._rows.takeAt(0)
            widget = item.widget()
            if widget is not None:
                widget.hide()
                widget.deleteLater()

    def refresh(self):
        self._clear()
        workflows = self._store.list()
        if not workflows:
            empty = QLabel("No saved workflows. Ask Mark to save an exact phrase and action sequence.")
            empty.setWordWrap(True)
            empty.setFont(hud_font(9))
            self._rows.addWidget(empty)
            self._rows.addStretch()
            return
        for row in workflows:
            self._add_row(row)
        self._rows.addStretch()

    def _add_row(self, row: dict):
        card = QWidget()
        card.setStyleSheet(f"background:{C.PANEL2}; border:1px solid {C.BORDER}; border-radius:8px;")
        layout = QVBoxLayout(card)
        layout.setContentsMargins(12, 10, 12, 10)
        layout.setSpacing(7)
        state = "ENABLED" if row.get("enabled") else "DRAFT — DISABLED"
        head = QLabel(f"{row['name']}  ·  {state}  ·  v{row['version']}")
        head.setWordWrap(True)
        head.setFont(hud_font(10))
        head.setStyleSheet(f"color:{C.ACC if row.get('enabled') else C.WARN}; border:0; background:transparent;")
        layout.addWidget(head)
        trigger = QLabel(f"Say exactly: {row['trigger']}")
        trigger.setWordWrap(True)
        trigger.setFont(hud_font(8))
        trigger.setStyleSheet(f"color:{C.TEXT}; border:0; background:transparent;")
        layout.addWidget(trigger)
        action_lines = []
        for index, step in enumerate(row.get("actions", []), 1):
            action_lines.append(f"{index}. {step['tool']}  {json.dumps(step['parameters'], ensure_ascii=False)}")
        detail = QLabel("\n".join(action_lines))
        detail.setWordWrap(True)
        detail.setTextInteractionFlags(Qt.TextInteractionFlag.TextSelectableByMouse)
        detail.setFont(hud_font(7))
        detail.setStyleSheet(f"color:{C.TEXT_MED}; border:0; background:transparent;")
        layout.addWidget(detail)

        name_edit = QLineEdit(row["name"])
        trigger_edit = QLineEdit(row["trigger"])
        steps_edit = QTextEdit()
        steps_edit.setPlainText(json.dumps(row["actions"], ensure_ascii=False, indent=2))
        steps_edit.setFixedHeight(96)
        for editor in (name_edit, trigger_edit, steps_edit):
            editor.setStyleSheet(f"QLineEdit,QTextEdit {{ background:{C.BG}; color:{C.TEXT}; border:1px solid {C.BORDER}; padding:5px; }}")
        edit_toggle = QPushButton("EDIT")
        edit_toggle.setCheckable(True)
        edit_form = QWidget()
        edit_layout = QVBoxLayout(edit_form)
        edit_layout.setContentsMargins(0, 0, 0, 0)
        edit_layout.addWidget(QLabel("Name")); edit_layout.addWidget(name_edit)
        edit_layout.addWidget(QLabel("Exact trigger")); edit_layout.addWidget(trigger_edit)
        edit_layout.addWidget(QLabel("Typed actions (JSON)")); edit_layout.addWidget(steps_edit)
        save_edit = QPushButton("SAVE AS NEW DRAFT VERSION")
        edit_layout.addWidget(save_edit)
        edit_form.hide()
        edit_toggle.toggled.connect(edit_form.setVisible)

        buttons = QHBoxLayout()
        if row.get("enabled"):
            disable = QPushButton("DISABLE")
            disable.clicked.connect(lambda _=False, wid=row["id"]: self._disable(wid))
            buttons.addWidget(disable)
        elif row.get("state") != "deleted":
            approve = QPushButton("APPROVE EXACT STEPS")
            approve.clicked.connect(lambda _=False, item=row: self._approve(item))
            buttons.addWidget(approve)
        buttons.addWidget(edit_toggle)
        remove = QPushButton("DELETE")
        remove.clicked.connect(lambda _=False, wid=row["id"], name=row["name"]: self._delete(wid, name))
        buttons.addWidget(remove)
        layout.addLayout(buttons)
        layout.addWidget(edit_form)
        save_edit.clicked.connect(lambda _=False, item=row, n=name_edit,
                                  t=trigger_edit, steps=steps_edit:
                                  self._save_edit(item, n.text(), t.text(), steps.toPlainText()))
        self._rows.addWidget(card)

    def _approve(self, row: dict):
        actions = "\n".join(
            f"{i}. {step['tool']} {json.dumps(step['parameters'], ensure_ascii=False)}"
            for i, step in enumerate(row.get("actions", []), 1))
        question = (f"Enable '{row['name']}' when the exact phrase '{row['trigger']}' is used?\n\n"
                    f"The workflow will run these actions:\n{actions}")
        answer = QMessageBox.question(self, "Approve workflow", question,
                                      QMessageBox.StandardButton.Yes | QMessageBox.StandardButton.No,
                                      QMessageBox.StandardButton.No)
        if answer == QMessageBox.StandardButton.Yes:
            self._store.review(row["id"], True)
            self.refresh()

    def _disable(self, workflow_id: str):
        self._store.review(workflow_id, False)
        self.refresh()

    def _delete(self, workflow_id: str, name: str):
        answer = QMessageBox.question(self, "Delete workflow", f"Delete '{name}' and its version history?",
                                      QMessageBox.StandardButton.Yes | QMessageBox.StandardButton.No,
                                      QMessageBox.StandardButton.No)
        if answer == QMessageBox.StandardButton.Yes:
            self._store.delete(workflow_id)
            self.refresh()

    def _save_edit(self, row: dict, name: str, trigger: str, raw_steps: str):
        try:
            actions = json.loads(raw_steps)
            self._store.update_draft(row["id"], name=name, trigger=trigger, steps=actions)
        except (ValueError, WorkflowError) as exc:
            QMessageBox.warning(self, "Workflow not saved", str(exc))
            return
        self.refresh()
