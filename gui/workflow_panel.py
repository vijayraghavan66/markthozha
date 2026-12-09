"""Owner review and editing UI for reusable typed workflows."""
from __future__ import annotations

import json

from PyQt6.QtCore import Qt, QTimer
from PyQt6.QtWidgets import (
    QCheckBox, QComboBox, QDialog, QHBoxLayout, QLabel, QLineEdit, QListWidget,
    QListWidgetItem, QMessageBox, QPushButton, QScrollArea, QSpinBox, QTextEdit,
    QVBoxLayout, QWidget, QFileDialog, QInputDialog,
)

from gui.style import hud_font, px_font
from gui.theme import C
from core.paths import memory_dir
from core.teach_mode import (
    TeachModeError, TargetApplication, discover_teachable_apps, get_teach_session,
    proposed_observed_steps,
)
from core.skill_import import SkillImportError, import_skill, read_skill_file
from core.workflows import (
    EXECUTABLE_SKILL_TYPES, INSTRUCTION_KINDS, SKILL_TYPES, WorkflowError, WorkflowStore,
)


class WorkflowPanel(QDialog):
    """Teach Mode plus owner review of typed skills and instructions."""

    def __init__(self, parent=None):
        super().__init__(parent)
        self.setWindowTitle("Learning Center")
        self.setModal(True)
        self.setMinimumSize(700, 650)
        self.resize(820, 860)
        self._store = WorkflowStore(memory_dir() / "workflows.json")
        self._session = get_teach_session()
        self._pending_events: list[dict] = []
        self._review_ready = False
        self._apps_by_id: dict[str, TargetApplication] = {}
        self.setStyleSheet(f"QDialog {{ background: {C.BG}; color: {C.TEXT}; }}")
        outer = QVBoxLayout(self)
        outer.setContentsMargins(20, 18, 20, 16)
        outer.setSpacing(10)
        title = QLabel("LEARNING CENTER")
        title.setFont(hud_font(13))
        title.setStyleSheet(f"color:{C.PRI};")
        outer.addWidget(title)
        intro = QLabel("Teach a scoped workflow or review saved instructions. Nothing executable runs until you approve its exact typed actions.")
        intro.setWordWrap(True)
        intro.setFont(hud_font(8))
        intro.setStyleSheet(f"color:{C.TEXT_MED};")
        outer.addWidget(intro)

        self._build_teach_controls(outer)

        saved = QLabel("SAVED SKILLS AND WORKFLOWS")
        saved.setFont(hud_font(10))
        saved.setStyleSheet(f"color:{C.PRI};")
        outer.addWidget(saved)
        import_skill_button = QPushButton("IMPORT REVIEWABLE SKILL.MD")
        import_skill_button.clicked.connect(self._import_instructional_skill)
        outer.addWidget(import_skill_button)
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
        self._teach_timer = QTimer(self)
        self._teach_timer.setInterval(500)
        self._teach_timer.timeout.connect(self._refresh_teach_state)
        self.refresh()
        self._refresh_teach_state()

    def _message(self, icon, title: str, text: str, *,
                 buttons=QMessageBox.StandardButton.Ok, default=None):
        box = QMessageBox(icon, str(title), str(text), buttons, self)
        box.setTextFormat(Qt.TextFormat.PlainText)
        if default is not None:
            box.setDefaultButton(default)
        return box.exec()

    def _build_teach_controls(self, outer):
        section = QWidget()
        section.setStyleSheet(f"background:{C.PANEL}; border:1px solid {C.BORDER}; border-radius:8px;")
        body = QVBoxLayout(section)
        body.setContentsMargins(12, 10, 12, 10)
        body.setSpacing(6)
        heading = QLabel("TEACH MODE · LOCAL ACCESSIBILITY OBSERVATION")
        heading.setFont(hud_font(9))
        heading.setStyleSheet(f"color:{C.PRI}; border:0; background:transparent;")
        body.addWidget(heading)
        scope = QLabel(
            "Select only personal apps. While active, Thozha observes semantic focus, menu, and window events in these apps. "
            "It stores no screenshots, window titles, text values, keystrokes, or coordinates. "
            "Leaving the selected apps, encountering a secure field/dialog, or locking the session stops observation."
        )
        scope.setWordWrap(True)
        scope.setFont(hud_font(7))
        scope.setStyleSheet(f"color:{C.TEXT_MED}; border:0; background:transparent;")
        body.addWidget(scope)

        self._app_list = QListWidget()
        self._app_list.setMaximumHeight(90)
        self._app_list.setStyleSheet(
            f"QListWidget {{ background:{C.BG}; color:{C.TEXT}; border:1px solid {C.BORDER}; }}"
        )
        self._apps_by_id.clear()
        for app in discover_teachable_apps():
            self._apps_by_id[app.bundle_id] = app
            item = QListWidgetItem(f"{app.name}  ·  {app.bundle_id}")
            item.setData(Qt.ItemDataRole.UserRole, app.bundle_id)
            item.setFlags(item.flags() | Qt.ItemFlag.ItemIsUserCheckable)
            item.setCheckState(Qt.CheckState.Unchecked)
            self._app_list.addItem(item)
        if not self._apps_by_id:
            empty = QListWidgetItem("No supported personal apps are currently running.")
            empty.setFlags(Qt.ItemFlag.NoItemFlags)
            self._app_list.addItem(empty)
        body.addWidget(self._app_list)

        row = QHBoxLayout()
        row.addWidget(QLabel("Session limit"))
        self._duration = QSpinBox()
        self._duration.setRange(30, 600)
        self._duration.setSingleStep(30)
        self._duration.setValue(300)
        self._duration.setSuffix(" sec")
        row.addWidget(self._duration)
        row.addStretch(1)
        body.addLayout(row)

        self._authorize = QCheckBox(
            "I authorize local observation of only the selected personal apps for this session."
        )
        self._authorize.setStyleSheet(f"color:{C.TEXT}; border:0; background:transparent;")
        body.addWidget(self._authorize)

        self._teach_status = QLabel("OBSERVATION OFF")
        self._teach_status.setTextFormat(Qt.TextFormat.PlainText)
        self._teach_status.setFont(hud_font(9))
        self._teach_status.setStyleSheet(f"color:{C.TEXT_MED}; border:0; background:transparent;")
        body.addWidget(self._teach_status)
        self._event_summary = QLabel("No events recorded.")
        self._event_summary.setTextFormat(Qt.TextFormat.PlainText)
        self._event_summary.setWordWrap(True)
        self._event_summary.setFont(hud_font(7))
        self._event_summary.setStyleSheet(f"color:{C.TEXT_MED}; border:0; background:transparent;")
        body.addWidget(self._event_summary)

        self._skill_name = QLineEdit()
        self._skill_name.setPlaceholderText("Skill name, e.g. Start my coding setup")
        self._skill_trigger = QLineEdit()
        self._skill_trigger.setPlaceholderText("Exact phrase, e.g. Start my coding setup")
        self._proposal_steps = QTextEdit()
        self._proposal_steps.setPlaceholderText("Observed, typed steps will appear here for your review.")
        self._proposal_steps.setFixedHeight(84)
        for editor in (self._skill_name, self._skill_trigger, self._proposal_steps):
            editor.setStyleSheet(
                f"QLineEdit,QTextEdit {{ background:{C.BG}; color:{C.TEXT}; "
                f"border:1px solid {C.BORDER}; padding:5px; }}"
            )
        body.addWidget(self._skill_name)
        body.addWidget(self._skill_trigger)
        body.addWidget(self._proposal_steps)

        buttons = QHBoxLayout()
        self._start_teach = QPushButton("START OBSERVING")
        self._stop_teach = QPushButton("STOP & REVIEW")
        self._save_teach = QPushButton("SAVE DISABLED DRAFT")
        self._discard_teach = QPushButton("DISCARD")
        self._stop_teach.setEnabled(False)
        self._save_teach.setEnabled(False)
        self._discard_teach.setEnabled(False)
        self._start_teach.clicked.connect(self._start_observation)
        self._stop_teach.clicked.connect(self._stop_observation)
        self._save_teach.clicked.connect(self._save_taught_draft)
        self._discard_teach.clicked.connect(self._discard_taught_draft)
        for button in (self._start_teach, self._stop_teach, self._save_teach, self._discard_teach):
            button.setFixedHeight(30)
            buttons.addWidget(button)
        body.addLayout(buttons)
        outer.addWidget(section)

    def _selected_apps(self) -> list[TargetApplication]:
        selected = []
        for index in range(self._app_list.count()):
            item = self._app_list.item(index)
            if item.checkState() == Qt.CheckState.Checked:
                app = self._apps_by_id.get(str(item.data(Qt.ItemDataRole.UserRole) or ""))
                if app:
                    selected.append(app)
        return selected

    def _start_observation(self):
        try:
            self._session.start(self._selected_apps(),
                                owner_authorized=self._authorize.isChecked(),
                                duration_seconds=self._duration.value())
        except TeachModeError as exc:
            self._message(QMessageBox.Icon.Warning, "Teach Mode did not start", str(exc))
            return
        self._review_ready = False
        self._pending_events = []
        self._proposal_steps.clear()
        self._event_summary.setText("Switch to one of the selected apps to demonstrate the workflow.")
        self._teach_timer.start()
        self._refresh_teach_state()

    def _refresh_teach_state(self):
        status = self._session.status()
        if status["state"] == "active":
            self._teach_status.setText(
                f"● LEARNING · {', '.join(status['selected_apps'])} · "
                f"{status['remaining_seconds']} sec remaining · {status['event_count']} events"
            )
            self._teach_status.setStyleSheet(f"color:{C.ACC}; border:0; background:transparent;")
            events = self._session.events_snapshot()[-6:]
            if events:
                lines = [f"{event['app_name']} · {event['event']} · {event['role']}"
                         + (f" · {event['control']}" if event.get("control") else "")
                         for event in events]
                self._event_summary.setText("\n".join(lines))
            self._start_teach.setEnabled(False)
            self._stop_teach.setEnabled(True)
        else:
            self._teach_timer.stop()
            self._teach_status.setText(
                f"OBSERVATION {status['state'].upper()}"
                + (f" · {status['stop_reason']}" if status.get("stop_reason") else "")
            )
            self._teach_status.setStyleSheet(f"color:{C.TEXT_MED}; border:0; background:transparent;")
            self._start_teach.setEnabled(bool(self._apps_by_id) and not self._review_ready)
            self._stop_teach.setEnabled(False)
            if not self._review_ready and status["event_count"]:
                self._prepare_review(self._session.take_review_events())

    def _stop_observation(self):
        self._prepare_review(self._session.take_review_events())
        self._teach_timer.stop()
        self._refresh_teach_state()

    def _prepare_review(self, events: list[dict]):
        self._pending_events = list(events)
        self._review_ready = True
        steps = proposed_observed_steps(events)
        self._proposal_steps.setPlainText(json.dumps(steps, ensure_ascii=False, indent=2))
        event_lines = [f"{event['app_name']} · {event['event']} · {event['role']}"
                       + (f" · {event['control']}" if event.get("control") else "")
                       for event in events]
        self._event_summary.setText("Observed locally (no window titles or content):\n" +
                                    ("\n".join(event_lines[-20:]) or "No supported events were captured."))
        self._save_teach.setEnabled(bool(steps))
        self._discard_teach.setEnabled(True)
        self._start_teach.setEnabled(False)

    def _save_taught_draft(self):
        try:
            name = self._skill_name.text().strip()
            trigger = self._skill_trigger.text().strip()
            steps = json.loads(self._proposal_steps.toPlainText())
            row = self._store.create_skill_draft(
                name, trigger, "native_desktop", steps,
                {"origin": "user_demonstration", "source": "local_accessibility_observation"},
            )
        except (ValueError, WorkflowError) as exc:
            self._message(QMessageBox.Icon.Warning, "Skill draft not saved", str(exc))
            return
        self._message(
            QMessageBox.Icon.Information, "Draft saved",
            f"{row['name']} was saved as disabled version {row['version']}. "
            "Review its typed steps below and approve it before execution."
        )
        self._pending_events = []
        self._review_ready = False
        self._proposal_steps.clear()
        self._save_teach.setEnabled(False)
        self._discard_teach.setEnabled(False)
        self._start_teach.setEnabled(bool(self._apps_by_id))
        self.refresh()

    def _discard_taught_draft(self):
        self._pending_events = []
        self._proposal_steps.clear()
        self._event_summary.setText("The demonstration was discarded; no skill was saved.")
        self._review_ready = False
        self._save_teach.setEnabled(False)
        self._discard_teach.setEnabled(False)
        self._start_teach.setEnabled(bool(self._apps_by_id))

    def _import_instructional_skill(self):
        answer = self._message(
            QMessageBox.Icon.Question, "Import instructional skill",
            "This reads one local SKILL.md file as untrusted text. It will not fetch a URL, "
            "verify source metadata online, run code, grant tools, or enter the assistant prompt. "
            "Do not import employer, confidential, or credential-containing content. Continue?",
            buttons=
            QMessageBox.StandardButton.Yes | QMessageBox.StandardButton.No,
            default=QMessageBox.StandardButton.No)
        if answer != QMessageBox.StandardButton.Yes:
            return
        path, _ = QFileDialog.getOpenFileName(
            self, "Choose SKILL.md", "", "Skill instructions (SKILL.md)")
        if not path:
            return
        fields = []
        for title, label in (("Source URL", "Pinned HTTPS source URL"),
                             ("Pinned revision", "Hex commit hash (7–64 digits)"),
                             ("License", "License identifier (for example, Apache-2.0)")):
            value, accepted = QInputDialog.getText(self, title, label)
            if not accepted:
                return
            fields.append(value.strip())
        try:
            parsed = read_skill_file(path, source=fields[0], revision=fields[1],
                                     license_id=fields[2])
            row = import_skill(self._store, parsed)
        except (SkillImportError, WorkflowError) as exc:
            self._message(QMessageBox.Icon.Warning, "Skill not imported", str(exc))
            return
        self._message(
            QMessageBox.Icon.Information, "Imported as disabled draft",
            f"{row['name']} was imported for review with pinned source/license metadata. "
            "Imported text stays out of the prompt and cannot execute. Review it, then use "
            "COPY AS OWNER GUIDANCE if you want to create a separate local draft.")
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
            empty = QLabel("No saved skills yet. Teach a scoped demonstration or explicitly ask Thozha to learn a preference.")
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
        skill_type = row.get("skill_type", "deterministic_local")
        if row.get("enabled"):
            state = "ENABLED"
        elif row.get("state") == "reviewed":
            state = "REVIEWED GUIDANCE · NO EXECUTOR"
        else:
            state = "DRAFT · DISABLED"
        head = QLabel()
        head.setTextFormat(Qt.TextFormat.PlainText)
        head.setText(f"{row['name']}  ·  {skill_type}  ·  {state}  ·  v{row['version']}")
        head.setWordWrap(True)
        head.setFont(hud_font(10))
        head.setStyleSheet(f"color:{C.ACC if row.get('enabled') else C.ACC2}; border:0; background:transparent;")
        layout.addWidget(head)
        trigger = QLabel()
        trigger.setTextFormat(Qt.TextFormat.PlainText)
        trigger.setText(f"Reference phrase: {row['trigger']}")
        trigger.setWordWrap(True)
        trigger.setFont(hud_font(8))
        trigger.setStyleSheet(f"color:{C.TEXT}; border:0; background:transparent;")
        layout.addWidget(trigger)
        action_lines = []
        if row.get("instruction_kind"):
            action_lines.append(f"instruction kind: {row['instruction_kind']}")
        if row.get("instructions"):
            action_lines.append(f"guidance: {row['instructions']}")
        provenance = row.get("provenance") or {}
        if provenance:
            action_lines.append(f"source: {provenance.get('origin')} · {provenance.get('source', '')}")
        if row.get("required_capabilities"):
            action_lines.append("capabilities: " + ", ".join(row["required_capabilities"]))
        for insight in self._store.learning_insights(row["id"]):
            action_lines.append("suggested review: " + insight)
        for run in row.get("run_history", [])[-5:]:
            action_lines.append(
                f"run v{run.get('version')} · {run.get('outcome')} · "
                f"{run.get('duration_ms', 0)} ms"
                + (f" · {run['failure_category']}" if run.get("failure_category") else ""))
        for index, step in enumerate(row.get("actions", []), 1):
            action_lines.append(f"{index}. {step['tool']}  {json.dumps(step['parameters'], ensure_ascii=False)}")
        detail = QLabel()
        detail.setTextFormat(Qt.TextFormat.PlainText)
        detail.setText("\n".join(action_lines))
        detail.setWordWrap(True)
        detail.setTextInteractionFlags(Qt.TextInteractionFlag.TextSelectableByMouse)
        detail.setFont(hud_font(7))
        detail.setStyleSheet(f"color:{C.TEXT_MED}; border:0; background:transparent;")
        layout.addWidget(detail)

        name_edit = QLineEdit(row["name"])
        trigger_edit = QLineEdit(row["trigger"])
        skill_type_edit = QComboBox()
        skill_type_edit.addItems(sorted(SKILL_TYPES))
        skill_type_edit.setCurrentText(skill_type)
        instruction_kind_edit = QComboBox()
        instruction_kind_edit.addItem("")
        instruction_kind_edit.addItems(sorted(INSTRUCTION_KINDS))
        instruction_kind_edit.setCurrentText(row.get("instruction_kind", ""))
        instructions_edit = QTextEdit()
        instructions_edit.setPlainText(row.get("instructions", ""))
        instructions_edit.setFixedHeight(72)
        steps_edit = QTextEdit()
        steps_edit.setPlainText(json.dumps(row["actions"], ensure_ascii=False, indent=2))
        steps_edit.setFixedHeight(96)
        for editor in (name_edit, trigger_edit, skill_type_edit,
                       instruction_kind_edit, instructions_edit, steps_edit):
            editor.setStyleSheet(f"QLineEdit,QTextEdit {{ background:{C.BG}; color:{C.TEXT}; border:1px solid {C.BORDER}; padding:5px; }}")
        edit_toggle = QPushButton("EDIT")
        edit_toggle.setCheckable(True)
        edit_form = QWidget()
        edit_layout = QVBoxLayout(edit_form)
        edit_layout.setContentsMargins(0, 0, 0, 0)
        edit_layout.addWidget(QLabel("Name")); edit_layout.addWidget(name_edit)
        edit_layout.addWidget(QLabel("Exact trigger")); edit_layout.addWidget(trigger_edit)
        edit_layout.addWidget(QLabel("Skill type")); edit_layout.addWidget(skill_type_edit)
        edit_layout.addWidget(QLabel("Instruction kind (instructional skills only)")); edit_layout.addWidget(instruction_kind_edit)
        edit_layout.addWidget(QLabel("Guidance text (non-executable)")); edit_layout.addWidget(instructions_edit)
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
        elif row.get("state") == "reviewed":
            revoke = QPushButton("REVOKE GUIDANCE" if skill_type == "instructional" else "REVOKE REVIEW")
            revoke.clicked.connect(lambda _=False, wid=row["id"]: self._disable(wid))
            buttons.addWidget(revoke)
        elif row.get("state") != "deleted":
            approve = QPushButton("APPROVE EXACT STEPS")
            if skill_type == "instructional":
                approve.setText("REVIEW IMPORT" if (row.get("provenance") or {}).get("origin") == "imported"
                                else "APPROVE GUIDANCE")
            approve.clicked.connect(lambda _=False, item=row: self._approve(item))
            buttons.addWidget(approve)
        if (row.get("skill_type") == "instructional"
                and (row.get("provenance") or {}).get("origin") == "imported"):
            copy_guidance = QPushButton("COPY AS OWNER GUIDANCE")
            copy_guidance.clicked.connect(lambda _=False, item=row:
                                          self._copy_imported_guidance(item))
            buttons.addWidget(copy_guidance)
        buttons.addWidget(edit_toggle)
        remove = QPushButton("DELETE")
        remove.clicked.connect(lambda _=False, wid=row["id"], name=row["name"]: self._delete(wid, name))
        buttons.addWidget(remove)
        layout.addLayout(buttons)

        versions = sorted({item.get("version") for item in row.get("versions", [])
                           if isinstance(item, dict) and type(item.get("version")) is int
                           and item["version"] > 0})
        if versions:
            restore_row = QHBoxLayout()
            restore_row.addWidget(QLabel("Version history"))
            version_pick = QComboBox()
            for version in versions:
                version_pick.addItem(f"v{version}", version)
            restore_row.addWidget(version_pick)
            restore_button = QPushButton("RESTORE AS NEW DRAFT")
            restore_button.clicked.connect(
                lambda _=False, wid=row["id"], pick=version_pick:
                self._restore_version(wid, pick.currentData()))
            restore_row.addWidget(restore_button)
            layout.addLayout(restore_row)
        layout.addWidget(edit_form)
        save_edit.clicked.connect(lambda _=False, item=row, n=name_edit, t=trigger_edit,
                                  kind=skill_type_edit, instruction_kind=instruction_kind_edit,
                                  instruction=instructions_edit, steps=steps_edit:
                                  self._save_edit(item, n.text(), t.text(), kind.currentText(),
                                                  instruction_kind.currentText(),
                                                  instruction.toPlainText(), steps.toPlainText()))
        self._rows.addWidget(card)

    def _approve(self, row: dict):
        provenance = row.get("provenance") or {}
        if row.get("skill_type") == "instructional" and provenance.get("origin") == "imported":
            question = (f"Record that you reviewed imported '{row['name']}'?\n\n"
                        f"Source: {provenance.get('source')}\n"
                        f"Revision: {provenance.get('revision')} · License: {provenance.get('license')}\n\n"
                        "This remains out of prompts and cannot execute. To use its text as guidance, "
                        "create a separate owner-authored copy and review that draft.")
        elif row.get("skill_type") == "instructional":
            question = (f"Approve the owner-authored guidance for '{row['name']}'?\n\n"
                        f"[{row.get('instruction_kind')}] {row.get('instructions')}\n\n"
                        "This informs relevant conversations; it cannot run tools or grant permissions.")
        elif row.get("skill_type") not in EXECUTABLE_SKILL_TYPES:
            question = (f"Review this {row.get('skill_type')} proposal for '{row['name']}'?\n\n"
                        f"{row.get('instructions')}\n\n"
                        "This records owner review only; it remains non-executable and grants no capabilities.")
        else:
            actions = "\n".join(
                f"{i}. {step['tool']} {json.dumps(step['parameters'], ensure_ascii=False)}"
                for i, step in enumerate(row.get("actions", []), 1))
            question = (f"Enable '{row['name']}' when the exact phrase '{row['trigger']}' is used?\n\n"
                        f"The workflow will run these exact actions:\n{actions}")
        answer = self._message(
            QMessageBox.Icon.Question, "Review skill", question,
            buttons=QMessageBox.StandardButton.Yes | QMessageBox.StandardButton.No,
            default=QMessageBox.StandardButton.No)
        if answer == QMessageBox.StandardButton.Yes:
            self._store.review(row["id"], True)
            self.refresh()

    def _copy_imported_guidance(self, row: dict):
        answer = self._message(
            QMessageBox.Icon.Question, "Create owner-authored draft",
            f"Create a separate local guidance draft from '{row['name']}'?\n\n"
            "The imported copy stays inert. This new draft has no tools, stays disabled, "
            "and must be reviewed again before it can inform conversations.",
            buttons=QMessageBox.StandardButton.Yes | QMessageBox.StandardButton.No,
            default=QMessageBox.StandardButton.No)
        if answer != QMessageBox.StandardButton.Yes:
            return
        try:
            copy = self._store.create_skill_draft(
                name=f"{row['name'][:110]} (local)",
                trigger=f"Owner guidance {row['id']}",
                skill_type="instructional", steps=[],
                provenance={"origin": "user_authored", "source": f"import_copy_{row['id']}"},
                instructions=row.get("instructions", ""),
                instruction_kind=row.get("instruction_kind") or "behavioral_guideline",
                required_capabilities=[],
            )
        except WorkflowError as exc:
            self._message(QMessageBox.Icon.Warning, "Draft not created", str(exc))
            return
        self._message(
            QMessageBox.Icon.Information, "Owner-authored draft created",
            f"{copy['name']} is disabled version {copy['version']}. Review it separately before use.")
        self.refresh()

    def _disable(self, workflow_id: str):
        self._store.review(workflow_id, False)
        self.refresh()

    def _restore_version(self, workflow_id: str, version: int):
        answer = self._message(
            QMessageBox.Icon.Question, "Restore version",
            f"Restore version {version} as a new disabled draft? It must be reviewed again before use.",
            buttons=QMessageBox.StandardButton.Yes | QMessageBox.StandardButton.No,
            default=QMessageBox.StandardButton.No)
        if answer != QMessageBox.StandardButton.Yes:
            return
        try:
            row = self._store.restore_version(workflow_id, version)
        except WorkflowError as exc:
            self._message(QMessageBox.Icon.Warning, "Version not restored", str(exc))
            return
        self._message(
            QMessageBox.Icon.Information, "Restored as draft",
            f"Version {version} was restored as disabled version {row['version']}. Review it before use.")
        self.refresh()

    def _delete(self, workflow_id: str, name: str):
        answer = self._message(
            QMessageBox.Icon.Question, "Delete skill",
            f"Delete '{name}' and its version history?",
            buttons=QMessageBox.StandardButton.Yes | QMessageBox.StandardButton.No,
            default=QMessageBox.StandardButton.No)
        if answer == QMessageBox.StandardButton.Yes:
            self._store.delete(workflow_id)
            self.refresh()

    def _save_edit(self, row: dict, name: str, trigger: str, skill_type: str,
                   instruction_kind: str, instructions: str, raw_steps: str):
        try:
            actions = json.loads(raw_steps)
            self._store.update_draft(row["id"], name=name, trigger=trigger,
                                     skill_type=skill_type, instruction_kind=instruction_kind,
                                     instructions=instructions, steps=actions)
        except (ValueError, WorkflowError) as exc:
            self._message(QMessageBox.Icon.Warning, "Skill not saved", str(exc))
            return
        self.refresh()

    def closeEvent(self, event):
        if self._session.state == "active":
            self._session.stop("Observation stopped because Learning Center closed.")
            self._teach_timer.stop()
        super().closeEvent(event)
