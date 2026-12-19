// The macOS look for Qt programs (Qt 5 and 6): Fusion with Klara's colours,
// and its own drawing for the widgets people see most. What is not handled
// here falls through to Fusion, so every widget keeps working.
//
// Windows are not the business of a style: Klara draws their title bars.
// Built for each Qt that is installed; chosen by style/klara-style.sh.
#include <QAbstractItemView>
#include <QApplication>
#include <QComboBox>
#include <QFileInfo>
#include <QIcon>
#include <QLineEdit>
#include <QMenu>
#include <QPainter>
#include <QPainterPath>
#include <QProxyStyle>
#include <QPushButton>
#include <QStyleFactory>
#include <QStyleOption>
#include <QStylePlugin>
#include <QTabBar>
#include <QToolButton>

namespace {

struct Colors {
	QColor window, base, side, bar, button, press, text, dim, off, line, edge, fill, fillMore, thumb;
	QColor accent{0x0a, 0x84, 0xff}, accentPress{0x00, 0x70, 0xe0};
};

// The same values as the GTK themes in style/data/themes.
Colors colors(bool dark) {
	const auto ink = [dark](qreal a) { QColor c(dark ? Qt::white : Qt::black); c.setAlphaF(a); return c; };
	Colors c;
	c.window = dark ? QColor(0x28, 0x28, 0x2b) : QColor(0xf2, 0xf2, 0xf5);
	c.base = dark ? QColor(0x1e, 0x1e, 0x20) : QColor(Qt::white);
	c.side = dark ? QColor(0x2a, 0x2a, 0x2e) : QColor(0xeb, 0xeb, 0xef);
	c.bar = dark ? QColor(0x32, 0x32, 0x36) : QColor(0xf7, 0xf7, 0xf9);
	c.button = dark ? QColor(0x5a, 0x5a, 0x5f) : QColor(Qt::white);
	c.press = dark ? QColor(0x70, 0x70, 0x76) : QColor(0xe4, 0xe4, 0xe8);
	c.text = dark ? QColor(0xec, 0xec, 0xee) : QColor(0x1d, 0x1d, 0x1f);
	c.dim = ink(dark ? 0.55 : 0.5);
	c.off = ink(dark ? 0.28 : 0.26);
	c.line = ink(0.1);
	c.edge = ink(dark ? 0.14 : 0.17);
	c.fill = ink(dark ? 0.09 : 0.07);
	c.fillMore = ink(dark ? 0.16 : 0.12);
	c.thumb = ink(dark ? 0.36 : 0.32);
	return c;
}

// A program may bring its own palette; follow it between light and dark.
Colors colors(const QStyleOption *o) { return colors(o->palette.color(QPalette::Window).lightness() < 128); }

constexpr int kMenuRadius = 10, kMenuPad = 5, kItemRadius = 5;

class KlaraStyle : public QProxyStyle {
	Q_OBJECT
public:
	KlaraStyle() : QProxyStyle(QStyleFactory::create(QStringLiteral("Fusion"))) {}

	QPalette standardPalette() const override {
		const Colors c = colors(false);
		QPalette p(c.text, c.button, Qt::white, QColor(0xc8, 0xc8, 0xcc), QColor(0xdc, 0xdc, 0xe0), c.text, Qt::white, c.base, c.window);
		p.setColor(QPalette::Midlight, QColor(0xf0, 0xf0, 0xf2));
		p.setColor(QPalette::Shadow, QColor(0x90, 0x90, 0x96));
		p.setColor(QPalette::AlternateBase, QColor(0xf5, 0xf5, 0xf7));
		p.setColor(QPalette::Highlight, c.accent);
		p.setColor(QPalette::HighlightedText, Qt::white);
		// Grey in windows behind. Qt repaints a window that comes to the front
		// only because these differ.
		p.setColor(QPalette::Inactive, QPalette::Highlight, QColor(0xd4, 0xd4, 0xd9));
		p.setColor(QPalette::Inactive, QPalette::HighlightedText, c.text);
		p.setColor(QPalette::Link, c.accentPress);
		p.setColor(QPalette::ToolTipBase, c.bar);
		p.setColor(QPalette::ToolTipText, c.text);
		p.setColor(QPalette::PlaceholderText, c.dim);
		for (const auto role : {QPalette::Text, QPalette::WindowText, QPalette::ButtonText}) p.setColor(QPalette::Disabled, role, c.off);
		return p;
	}

	void polish(QPalette &p) override { p = standardPalette(); }

	using QProxyStyle::polish;
	void polish(QApplication *app) override {
		QProxyStyle::polish(app);
		// Without a platform theme Qt knows no icons but its own old ones.
		if (QIcon::themeName().isEmpty() || QIcon::themeName() == QLatin1String("hicolor")) {
			for (const char *name : {"Papirus", "breeze", "Adwaita"}) {
				if (!hasIcons(QLatin1String(name))) continue;
				QIcon::setThemeName(QLatin1String(name));
				break;
			}
		}
		// The font of the desktop, unless a platform theme or the program has one.
		if (!qEnvironmentVariableIsEmpty("QT_QPA_PLATFORMTHEME")) return;
		QFont f = QApplication::font();
		if (f.family() != QLatin1String("Sans Serif") && f.family() != QLatin1String("Sans")) return;
		f.setFamilies({QStringLiteral("Ubuntu"), QStringLiteral("Adwaita Sans"), QStringLiteral("Cantarell"), QStringLiteral("DejaVu Sans")});
		f.setPointSize(10);
		QApplication::setFont(f);
	}

	void polish(QWidget *w) override {
		QProxyStyle::polish(w);
		// Menus have round corners, so what lies behind must show there.
		if (isMenu(w)) w->setAttribute(Qt::WA_TranslucentBackground);
		if (qobject_cast<QPushButton *>(w) || qobject_cast<QComboBox *>(w) || qobject_cast<QTabBar *>(w) || w->inherits("QScrollBar"))
			w->setAttribute(Qt::WA_Hover);
	}

	int pixelMetric(PixelMetric m, const QStyleOption *o, const QWidget *w) const override {
		switch (m) {
		case PM_ButtonShiftHorizontal: case PM_ButtonShiftVertical: return 0;
		case PM_ButtonDefaultIndicator: return 0;
		case PM_IndicatorWidth: case PM_IndicatorHeight: return 15;
		case PM_ExclusiveIndicatorWidth: case PM_ExclusiveIndicatorHeight: return 15;
		case PM_CheckBoxLabelSpacing: case PM_RadioButtonLabelSpacing: return 6;
		case PM_ScrollBarExtent: return 13;
		case PM_ScrollBarSliderMin: return 34;
		case PM_SliderThickness: case PM_SliderControlThickness: case PM_SliderLength: return 20;
		case PM_MenuHMargin: case PM_MenuVMargin: return kMenuPad;
		case PM_MenuPanelWidth: return 0;
		case PM_SmallIconSize: return 16;
		case PM_TabBarTabShiftHorizontal: case PM_TabBarTabShiftVertical: return 0;
		case PM_TabBarTabOverlap: case PM_TabBarBaseOverlap: return 0;
		case PM_TabBarTabHSpace: return 26;
		case PM_TabBarTabVSpace: return 10;
		case PM_SplitterWidth: return 1;
		case PM_ToolBarHandleExtent: return 8;
		default: return QProxyStyle::pixelMetric(m, o, w);
		}
	}

	int styleHint(StyleHint h, const QStyleOption *o, const QWidget *w, QStyleHintReturn *r) const override {
		switch (h) {
		case SH_DialogButtonLayout: return 1; // QDialogButtonBox::MacLayout: OK at the far right
		case SH_DialogButtonBox_ButtonsHaveIcons: return 0;
		case SH_ScrollBar_LeftClickAbsolutePosition: return 1;
		case SH_EtchDisabledText: case SH_UnderlineShortcut: return 0;
		case SH_ComboBox_Popup: return 0;
		case SH_TabBar_Alignment: return Qt::AlignCenter;
		case SH_ItemView_ShowDecorationSelected: return 1;
		case SH_Menu_SubMenuPopupDelay: return 160;
		case SH_FormLayoutFormAlignment: return Qt::AlignHCenter | Qt::AlignTop;
		case SH_FormLayoutLabelAlignment: return Qt::AlignRight;
		default: return QProxyStyle::styleHint(h, o, w, r);
		}
	}

	QSize sizeFromContents(ContentsType t, const QStyleOption *o, const QSize &size, const QWidget *w) const override {
		QSize s = QProxyStyle::sizeFromContents(t, o, size, w);
		switch (t) {
		case CT_PushButton:
			if (const auto *b = qstyleoption_cast<const QStyleOptionButton *>(o)) return QSize(qMax(b->text.isEmpty() ? 0 : 76, size.width() + 26), qMax(26, size.height() + 10));
			return s;
		case CT_ComboBox: return QSize(s.width() + 4, qMax(26, size.height() + 10));
		case CT_LineEdit: case CT_SpinBox: return QSize(s.width(), qMax(26, s.height()));
		case CT_MenuItem:
			if (const auto *m = qstyleoption_cast<const QStyleOptionMenuItem *>(o)) {
				if (m->menuItemType == QStyleOptionMenuItem::Separator) return QSize(s.width(), 11);
				// Size of the text (a tab stands before the shortcut) and room
				// for the tick or icon and the submenu's arrow.
				return QSize(size.width() + textLeft(m) + (m->text.contains(QLatin1Char('\t')) ? 34 : 14) + (m->menuItemType == QStyleOptionMenuItem::SubMenu ? 12 : 0), qMax(24, o->fontMetrics.height() + 7));
			}
			return s;
		case CT_MenuBarItem: return QSize(size.width() + 18, qMax(24, size.height() + 6));
		default: return s;
		}
	}

	QRect subElementRect(SubElement e, const QStyleOption *o, const QWidget *w) const override {
		if (e == SE_LineEditContents) return QProxyStyle::subElementRect(e, o, w).adjusted(3, 0, -3, 0);
		if (e == SE_ProgressBarGroove || e == SE_ProgressBarContents) return o->rect;
		if (e == SE_PushButtonContents) return o->rect.adjusted(6, 2, -6, -2);
		return QProxyStyle::subElementRect(e, o, w);
	}

	QRect subControlRect(ComplexControl cc, const QStyleOptionComplex *o, SubControl sc, const QWidget *w) const override {
		const QRect r = o->rect;
		if (cc == CC_ComboBox) {
			const bool editable = isEditable(o);
			if (sc == SC_ComboBoxArrow) return visualRect(o->direction, r, QRect(r.right() - 23, r.top(), 24, r.height()));
			if (sc == SC_ComboBoxEditField) return visualRect(o->direction, r, r.adjusted(editable ? 4 : 10, 2, -25, -2));
		}
		if (cc == CC_GroupBox && sc == SC_GroupBoxLabel) return QProxyStyle::subControlRect(cc, o, sc, w).translated(o->direction == Qt::RightToLeft ? -4 : 4, 0);
		if (cc == CC_ScrollBar) {
			// No arrows: the groove is all of it.
			const auto *s = qstyleoption_cast<const QStyleOptionSlider *>(o);
			if (s && sc == SC_ScrollBarGroove) return r;
			if (s && (sc == SC_ScrollBarAddLine || sc == SC_ScrollBarSubLine)) return {};
			if (s && (sc == SC_ScrollBarSlider || sc == SC_ScrollBarAddPage || sc == SC_ScrollBarSubPage)) {
				const bool h = s->orientation == Qt::Horizontal;
				const int length = h ? r.width() : r.height();
				const qint64 range = qint64(s->maximum) - s->minimum;
				int thumb = length;
				if (range > 0) thumb = qBound(qMin(length, pixelMetric(PM_ScrollBarSliderMin, o, w)), int(qint64(s->pageStep) * length / (range + s->pageStep)), length);
				const int at = sliderPositionFromValue(s->minimum, s->maximum, s->sliderPosition, length - thumb, s->upsideDown);
				const int from = sc == SC_ScrollBarSubPage ? 0 : sc == SC_ScrollBarSlider ? at : at + thumb;
				const int to = sc == SC_ScrollBarSubPage ? at : sc == SC_ScrollBarSlider ? at + thumb : length;
				return h ? QRect(r.left() + from, r.top(), to - from, r.height()) : QRect(r.left(), r.top() + from, r.width(), to - from);
			}
		}
		return QProxyStyle::subControlRect(cc, o, sc, w);
	}

	void drawPrimitive(PrimitiveElement e, const QStyleOption *o, QPainter *p, const QWidget *w) const override {
		const Colors c = colors(o);
		const bool on = o->state & State_Enabled;
		const Painter guard(p);
		switch (e) {
		case PE_PanelButtonCommand: {
			const auto *b = qstyleoption_cast<const QStyleOptionButton *>(o);
			const bool flat = b && (b->features & QStyleOptionButton::Flat);
			const bool main = b && (b->features & QStyleOptionButton::DefaultButton) && on && (o->state & State_Active);
			const bool down = o->state & (State_Sunken | State_On);
			if (flat) {
				if (down || (o->state & State_MouseOver)) fill(p, o->rect, 6, down ? c.fillMore : c.fill);
			} else {
				drawButton(p, o->rect, main ? (down ? c.accentPress : c.accent) : down ? c.press : c.button, main ? QColor(0, 0, 0, 30) : c.edge, on);
			}
			return;
		}
		case PE_PanelButtonTool:
		case PE_PanelButtonBevel:
		case PE_IndicatorButtonDropDown:
			if (!(o->state & State_AutoRaise) && e != PE_IndicatorButtonDropDown) drawButton(p, o->rect, (o->state & (State_Sunken | State_On)) ? c.press : c.button, c.edge, on);
			else if (o->state & (State_Sunken | State_On)) fill(p, o->rect, 6, c.fillMore);
			else if (on && (o->state & State_MouseOver)) fill(p, o->rect, 6, c.fill);
			return;
		case PE_FrameFocusRect:
			return; // the widgets below draw their own ring
		case PE_PanelLineEdit:
		case PE_FrameLineEdit: {
			const auto *f = qstyleoption_cast<const QStyleOptionFrame *>(o);
			if (f && f->lineWidth <= 0) { // inside a spin box, or frameless on purpose
				if (e == PE_PanelLineEdit && !(w && w->parentWidget() && (w->parentWidget()->inherits("QAbstractSpinBox") || w->parentWidget()->inherits("QComboBox"))))
					p->fillRect(o->rect, o->palette.brush(QPalette::Base));
				return;
			}
			drawField(p, o->rect, o->palette.color(QPalette::Base), c, on && (o->state & State_HasFocus), on);
			return;
		}
		case PE_IndicatorCheckBox:
		case PE_IndicatorItemViewItemCheck: {
			const QRectF r = square(o->rect);
			const bool set = o->state & (State_On | State_NoChange);
			p->setOpacity(on ? 1 : 0.45);
			const bool lit = set && (o->state & State_Active);
			box(p, r, 4, lit ? c.accent : set ? c.fillMore : (o->state & State_Sunken) ? c.press : c.base, lit ? QColor(Qt::transparent) : c.edge);
			if (o->state & State_HasFocus && o->state & State_KeyboardFocusChange) ring(p, r, 5, c.accent);
			if (!set) return;
			p->setPen(QPen(lit ? QColor(Qt::white) : c.text, 1.9, Qt::SolidLine, Qt::RoundCap, Qt::RoundJoin));
			const qreal k = r.width() / 15;
			if (o->state & State_NoChange) {
				p->drawLine(r.topLeft() + QPointF(4, 7.5) * k, r.topLeft() + QPointF(11, 7.5) * k);
			} else {
				const QPointF tick[] = {r.topLeft() + QPointF(3.8, 8) * k, r.topLeft() + QPointF(6.4, 10.8) * k, r.topLeft() + QPointF(11.2, 4.4) * k};
				p->drawPolyline(tick, 3);
			}
			return;
		}
		case PE_IndicatorRadioButton: {
			const QRectF r = square(o->rect);
			const bool set = o->state & State_On, lit = set && (o->state & State_Active);
			p->setOpacity(on ? 1 : 0.45);
			box(p, r, r.width() / 2, lit ? c.accent : set ? c.fillMore : (o->state & State_Sunken) ? c.press : c.base, lit ? QColor(Qt::transparent) : c.edge);
			if (o->state & State_HasFocus && o->state & State_KeyboardFocusChange) ring(p, r, r.width() / 2, c.accent);
			if (!set) return;
			p->setPen(Qt::NoPen);
			p->setBrush(lit ? QColor(Qt::white) : c.text);
			p->drawEllipse(r.center(), r.width() * 0.18, r.width() * 0.18);
			return;
		}
		case PE_PanelMenu: {
			p->setCompositionMode(QPainter::CompositionMode_Source);
			p->fillRect(o->rect, Qt::transparent);
			p->setCompositionMode(QPainter::CompositionMode_SourceOver);
			box(p, QRectF(o->rect), kMenuRadius, c.bar, c.edge);
			return;
		}
		case PE_FrameMenu:
			return;
		case PE_PanelTipLabel:
			box(p, QRectF(o->rect), 0, c.bar, c.edge);
			return;
		case PE_PanelMenuBar:
			return;
		case PE_FrameGroupBox:
			box(p, QRectF(o->rect), 8, soft(c.text), c.line);
			return;
		case PE_Frame: // around lists and text areas
			p->setBrush(Qt::NoBrush);
			p->setPen(c.line);
			p->drawRect(QRectF(o->rect).adjusted(0.5, 0.5, -0.5, -0.5));
			return;
		case PE_FrameTabWidget:
			box(p, QRectF(o->rect), 8, soft(c.text), c.line);
			return;
		case PE_FrameTabBarBase:
			return;
		case PE_FrameStatusBarItem:
			return;
		default:
			break;
		}
		QProxyStyle::drawPrimitive(e, o, p, w);
	}

	void drawControl(ControlElement e, const QStyleOption *o, QPainter *p, const QWidget *w) const override {
		const Colors c = colors(o);
		const bool on = o->state & State_Enabled;
		const Painter guard(p);
		switch (e) {
		case CE_PushButton:
			QProxyStyle::drawControl(e, o, p, w);
			if (o->state & State_HasFocus && o->state & State_KeyboardFocusChange) ring(p, QRectF(o->rect).adjusted(2, 2, -2, -2), 6, c.accent);
			return;
		case CE_PushButtonLabel:
			if (const auto *b = qstyleoption_cast<const QStyleOptionButton *>(o)) {
				QStyleOptionButton x(*b);
				if ((b->features & QStyleOptionButton::DefaultButton) && !(b->features & QStyleOptionButton::Flat) && on && (o->state & State_Active))
					x.palette.setColor(QPalette::ButtonText, Qt::white);
				QProxyStyle::drawControl(e, &x, p, w);
			}
			return;
		case CE_MenuItem:
		case CE_MenuTearoff:
			if (const auto *m = qstyleoption_cast<const QStyleOptionMenuItem *>(o)) drawMenuItem(m, p, c);
			return;
		case CE_MenuEmptyArea:
		case CE_MenuHMargin: case CE_MenuVMargin:
			return;
		case CE_MenuBarEmptyArea:
			p->fillRect(o->rect, o->palette.window());
			return;
		case CE_MenuBarItem:
			if (const auto *m = qstyleoption_cast<const QStyleOptionMenuItem *>(o)) {
				p->fillRect(o->rect, o->palette.window());
				if (on && (o->state & (State_Selected | State_Sunken))) fill(p, o->rect.adjusted(1, 1, -1, -1), kItemRadius, c.fillMore);
				drawItemText(p, o->rect, Qt::AlignCenter | Qt::TextHideMnemonic | Qt::TextSingleLine, o->palette, on, m->text, QPalette::WindowText);
			}
			return;
		case CE_TabBarTabShape: {
			const auto *t = qstyleoption_cast<const QStyleOptionTab *>(o);
			const bool upright = t && (t->shape == QTabBar::RoundedWest || t->shape == QTabBar::RoundedEast || t->shape == QTabBar::TriangularWest || t->shape == QTabBar::TriangularEast);
			const QRect r = upright ? o->rect.adjusted(1, 0, -1, 0) : o->rect.adjusted(0, 1, 0, -1);
			if (o->state & State_Selected) drawButton(p, r, c.button, c.line, on);
			else if (on && (o->state & State_MouseOver)) fill(p, r, 6, c.fill);
			return;
		}
		case CE_ProgressBarGroove:
		case CE_ProgressBarContents: {
			const auto *b = qstyleoption_cast<const QStyleOptionProgressBar *>(o);
			if (!b) break;
			const bool flat = o->state & State_Horizontal;
			QRectF r(o->rect);
			if (flat) r = QRectF(r.left(), r.center().y() - 3, r.width(), 6);
			else r = QRectF(r.center().x() - 3, r.top(), 6, r.height());
			if (e == CE_ProgressBarGroove) {
				fill(p, r, 3, c.fillMore);
				return;
			}
			const bool busy = b->minimum == 0 && b->maximum == 0;
			if (busy) break; // Fusion moves it
			const qreal part = qBound(0.0, qreal(qint64(b->progress) - b->minimum) / qMax(qint64(1), qint64(b->maximum) - b->minimum), 1.0);
			if (part <= 0) return;
			const bool back = flat ? b->invertedAppearance != (o->direction == Qt::RightToLeft) : b->invertedAppearance;
			if (flat) r = back ? r.adjusted(r.width() * (1 - part), 0, 0, 0) : r.adjusted(0, 0, -r.width() * (1 - part), 0);
			else r = back ? r.adjusted(0, 0, 0, -r.height() * (1 - part)) : r.adjusted(0, r.height() * (1 - part), 0, 0);
			fill(p, r, 3, on ? c.accent : c.off);
			return;
		}
		case CE_ProgressBarLabel:
			return; // the bar says it
		case CE_ToolBar:
			p->fillRect(o->rect, o->palette.window());
			return;
		case CE_HeaderSection:
			p->fillRect(o->rect, (o->state & State_Sunken) ? QBrush(c.press) : o->palette.base());
			p->setPen(c.line);
			p->drawLine(o->rect.bottomLeft(), o->rect.bottomRight());
			if (o->state & State_Horizontal) p->drawLine(o->rect.right(), o->rect.top() + 5, o->rect.right(), o->rect.bottom() - 5);
			return;
		case CE_Splitter:
			p->fillRect(o->rect, c.line);
			return;
		case CE_RubberBand:
			box(p, QRectF(o->rect), 2, QColor(0x0a, 0x84, 0xff, 50), QColor(0x0a, 0x84, 0xff, 150));
			return;
		default:
			break;
		}
		QProxyStyle::drawControl(e, o, p, w);
	}

	void drawComplexControl(ComplexControl cc, const QStyleOptionComplex *o, QPainter *p, const QWidget *w) const override {
		const Colors c = colors(o);
		const bool on = o->state & State_Enabled;
		const Painter guard(p);
		switch (cc) {
		case CC_ComboBox: {
			const bool editable = isEditable(o);
			if (editable) drawField(p, o->rect, o->palette.color(QPalette::Base), c, on && (o->state & State_HasFocus), on);
			else drawButton(p, o->rect, (o->state & (State_Sunken | State_On)) ? c.press : c.button, c.edge, on);
			const QRectF a = QRectF(subControlRect(cc, o, SC_ComboBoxArrow, w));
			// The two small arrows of a pop-up button.
			const QRectF cap(a.center().x() - 8, a.center().y() - 8, 16, 16);
			if (on) fill(p, cap, 5, (o->state & State_Active) ? c.accent : c.fillMore);
			p->setPen(QPen(!on ? c.off : (o->state & State_Active) ? QColor(Qt::white) : c.text, 1.5, Qt::SolidLine, Qt::RoundCap, Qt::RoundJoin));
			for (const int s : {-1, 1}) {
				const QPointF v[] = {cap.center() + QPointF(-2.8, s * 2.2), cap.center() + QPointF(0, s * 5), cap.center() + QPointF(2.8, s * 2.2)};
				p->drawPolyline(v, 3);
			}
			if (!editable && (o->state & State_HasFocus) && (o->state & State_KeyboardFocusChange)) ring(p, QRectF(o->rect).adjusted(2, 2, -2, -2), 6, c.accent);
			return;
		}
		case CC_SpinBox: {
			const auto *s = qstyleoption_cast<const QStyleOptionSpinBox *>(o);
			if (!s) break;
			if (s->frame) drawField(p, o->rect, o->palette.color(QPalette::Base), c, on && (o->state & State_HasFocus), on);
			if (s->buttonSymbols == QAbstractSpinBox::NoButtons) return;
			const QRect up = subControlRect(cc, o, SC_SpinBoxUp, w), down = subControlRect(cc, o, SC_SpinBoxDown, w);
			fill(p, QRectF(up.united(down)).adjusted(0, 2, -2, -2), 4, c.fill);
			for (const bool isUp : {true, false}) {
				const bool can = on && (s->stepEnabled & (isUp ? QAbstractSpinBox::StepUpEnabled : QAbstractSpinBox::StepDownEnabled));
				const bool held = (o->activeSubControls & (isUp ? SC_SpinBoxUp : SC_SpinBoxDown)) && (o->state & State_Sunken);
				const QPointF m = QRectF(isUp ? up : down).center() + QPointF(-1, isUp ? 1 : -1);
				const int y = isUp ? -1 : 1;
				p->setPen(QPen(held ? c.accent : can ? c.text : c.off, 1.5, Qt::SolidLine, Qt::RoundCap, Qt::RoundJoin));
				const QPointF v[] = {m + QPointF(-2.8, -y * 1.4), m + QPointF(0, y * 1.4), m + QPointF(2.8, -y * 1.4)};
				p->drawPolyline(v, 3);
			}
			return;
		}
		case CC_Slider: {
			const auto *s = qstyleoption_cast<const QStyleOptionSlider *>(o);
			if (!s) break;
			const bool flat = s->orientation == Qt::Horizontal;
			if (s->subControls & SC_SliderTickmarks) {
				QStyleOptionSlider ticks(*s);
				ticks.subControls = SC_SliderTickmarks;
				QProxyStyle::drawComplexControl(cc, &ticks, p, w);
			}
			const QRectF g(subControlRect(cc, o, SC_SliderGroove, w)), h(subControlRect(cc, o, SC_SliderHandle, w));
			const QRectF line = flat ? QRectF(g.left() + 2, h.center().y() - 2, g.width() - 4, 4) : QRectF(h.center().x() - 2, g.top() + 2, 4, g.height() - 4);
			fill(p, line, 2, c.fillMore);
			QRectF used = line;
			if (flat) s->upsideDown ? used.setLeft(h.center().x()) : used.setRight(h.center().x());
			else s->upsideDown ? used.setTop(h.center().y()) : used.setBottom(h.center().y());
			fill(p, used, 2, on ? c.accent : c.off);
			const QRectF knob(h.center().x() - 8.5, h.center().y() - 8.5, 17, 17);
			fill(p, knob.translated(0, 0.8).adjusted(-0.6, -0.6, 0.6, 0.6), 9, QColor(0, 0, 0, 34));
			box(p, knob, 8.5, (o->state & State_Sunken) ? QColor(0xec, 0xec, 0xef) : QColor(Qt::white), QColor(0, 0, 0, 36));
			if (o->state & State_HasFocus && o->state & State_KeyboardFocusChange) ring(p, knob, 8.5, c.accent);
			return;
		}
		case CC_ScrollBar: {
			const auto *s = qstyleoption_cast<const QStyleOptionSlider *>(o);
			if (!s) break;
			if (s->maximum <= s->minimum) return;
			const QRectF t(subControlRect(cc, o, SC_ScrollBarSlider, w));
			const bool hot = o->state & (State_MouseOver | State_Sunken);
			const qreal thick = hot ? 8 : 7;
			fill(p, s->orientation == Qt::Horizontal ? QRectF(t.left() + 2, t.center().y() - thick / 2, t.width() - 4, thick)
				: QRectF(t.center().x() - thick / 2, t.top() + 2, thick, t.height() - 4), thick / 2, hot ? c.dim : c.thumb);
			return;
		}
		default:
			break;
		}
		QProxyStyle::drawComplexControl(cc, o, p, w);
	}

private:
	// Puts the painter back as it was, however the drawing ends.
	struct Painter {
		explicit Painter(QPainter *p) : p(p) { p->save(); p->setRenderHint(QPainter::Antialiasing); }
		~Painter() { p->restore(); }
		Painter(const Painter &) = delete;
		QPainter *p;
	};

	static bool hasIcons(const QString &theme) {
		for (const QString &dir : QIcon::themeSearchPaths())
			if (QFileInfo::exists(dir + QLatin1Char('/') + theme + QLatin1String("/index.theme"))) return true;
		return false;
	}

	static bool isMenu(const QWidget *w) { return qobject_cast<const QMenu *>(w); }

	static bool isEditable(const QStyleOptionComplex *o) {
		const auto *c = qstyleoption_cast<const QStyleOptionComboBox *>(o);
		return c && c->editable;
	}

	static QColor soft(QColor ink) { ink.setAlphaF(0.03); return ink; }

	static QRectF square(const QRect &r) {
		const qreal s = qMin(r.width(), r.height());
		return QRectF(r.x() + (r.width() - s) / 2, r.y() + (r.height() - s) / 2, s, s);
	}

	static void fill(QPainter *p, const QRectF &r, qreal radius, const QColor &color) {
		p->setPen(Qt::NoPen);
		p->setBrush(color);
		p->drawRoundedRect(r, radius, radius);
	}

	static void box(QPainter *p, const QRectF &r, qreal radius, const QColor &color, const QColor &edge) {
		p->setPen(edge.alpha() ? QPen(edge, 1) : QPen(Qt::NoPen));
		p->setBrush(color);
		p->drawRoundedRect(edge.alpha() ? r.adjusted(0.5, 0.5, -0.5, -0.5) : r, radius, radius);
	}

	static void ring(QPainter *p, const QRectF &r, qreal radius, QColor color) {
		color.setAlphaF(0.5);
		p->setPen(QPen(color, 3));
		p->setBrush(Qt::NoBrush);
		p->drawRoundedRect(r.adjusted(-0.5, -0.5, 0.5, 0.5), radius, radius);
	}

	// Two pixels around a button are free for shadow and focus ring.
	static void drawButton(QPainter *p, const QRect &rect, const QColor &color, const QColor &edge, bool on) {
		const QRectF r = QRectF(rect).adjusted(2, 2, -2, -2);
		p->setOpacity(on ? 1 : 0.5);
		if (on) fill(p, r.translated(0, 0.9), 6, QColor(0, 0, 0, 20));
		box(p, r, 6, color, edge);
		p->setOpacity(1);
	}

	static void drawField(QPainter *p, const QRect &rect, const QColor &base, const Colors &c, bool focus, bool on) {
		const QRectF r = QRectF(rect).adjusted(2, 2, -2, -2);
		p->setOpacity(on ? 1 : 0.5);
		if (focus) ring(p, r, 6, c.accent);
		box(p, r, 6, base, focus ? c.accent : c.edge);
		p->setOpacity(1);
	}

	// Where the text of a menu item begins: after the tick and the icon.
	static int textLeft(const QStyleOptionMenuItem *m) {
		return 9 + (m->menuHasCheckableItems ? 15 : 0) + (m->maxIconWidth > 0 ? m->maxIconWidth + 4 : 0);
	}

	void drawMenuItem(const QStyleOptionMenuItem *m, QPainter *p, const Colors &c) const {
		const QRect r = m->rect;
		if (m->menuItemType == QStyleOptionMenuItem::Separator) {
			p->fillRect(QRect(r.left() + 9, r.center().y(), r.width() - 18, 1), c.line);
			return;
		}
		const bool on = m->state & State_Enabled, hot = on && (m->state & State_Selected), rtl = m->direction == Qt::RightToLeft;
		if (hot) fill(p, r, kItemRadius, c.accent);
		const QColor ink = hot ? QColor(Qt::white) : on ? c.text : c.off;
		const auto place = [&](int x, int width) { return visualRect(m->direction, r, QRect(r.left() + x, r.top(), width, r.height())); };
		if (m->checkType != QStyleOptionMenuItem::NotCheckable && m->checked) {
			const QPointF o = QRectF(place(6, 14)).center();
			p->setPen(QPen(ink, 1.7, Qt::SolidLine, Qt::RoundCap, Qt::RoundJoin));
			const QPointF tick[] = {o + QPointF(-3.6, 0.4), o + QPointF(-1, 3.2), o + QPointF(3.8, -3.4)};
			p->drawPolyline(tick, 3);
		}
		const int left = textLeft(m);
		if (!m->icon.isNull()) {
			const int size = pixelMetric(PM_SmallIconSize, m, nullptr);
			const QRect at = place(left - m->maxIconWidth - 4, m->maxIconWidth);
			m->icon.paint(p, QRect(at.left(), at.center().y() - size / 2, size, size), Qt::AlignCenter, on ? QIcon::Normal : QIcon::Disabled);
		}
		p->setFont(m->font);
		p->setPen(ink);
		const int flags = Qt::AlignVCenter | Qt::TextHideMnemonic | Qt::TextSingleLine | Qt::TextDontClip;
		const QString text = m->text.section(QLatin1Char('\t'), 0, 0), keys = m->text.section(QLatin1Char('\t'), 1);
		p->drawText(place(left, r.width() - left - 9), flags | (rtl ? Qt::AlignRight : Qt::AlignLeft), text);
		if (!keys.isEmpty()) {
			if (!hot && on) p->setPen(c.dim);
			p->drawText(place(left, r.width() - left - 9), flags | (rtl ? Qt::AlignLeft : Qt::AlignRight), keys);
		}
		if (m->menuItemType == QStyleOptionMenuItem::SubMenu) {
			const QPointF o = QRectF(place(r.width() - 17, 10)).center();
			const qreal d = rtl ? -1 : 1;
			p->setPen(QPen(ink, 1.6, Qt::SolidLine, Qt::RoundCap, Qt::RoundJoin));
			const QPointF v[] = {o + QPointF(-1.8 * d, -3.6), o + QPointF(1.8 * d, 0), o + QPointF(-1.8 * d, 3.6)};
			p->drawPolyline(v, 3);
		}
	}
};

class KlaraStylePlugin : public QStylePlugin {
	Q_OBJECT
	Q_PLUGIN_METADATA(IID QStyleFactoryInterface_iid FILE "klara.json")
public:
	QStyle *create(const QString &key) override { return key.compare(QLatin1String("klara"), Qt::CaseInsensitive) ? nullptr : new KlaraStyle; }
};

} // namespace

#include "klarastyle.moc"
