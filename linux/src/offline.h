#pragma once

#include <QNetworkAccessManager>
#include <QQmlNetworkAccessManagerFactory>

// The window loads nothing over the network. What agents write is shown as
// rich text, and an address in it must not be fetched just by being shown.
class OfflineFactory : public QQmlNetworkAccessManagerFactory {
public:
    QNetworkAccessManager *create(QObject *parent) override {
        class Offline : public QNetworkAccessManager {
        public:
            using QNetworkAccessManager::QNetworkAccessManager;

        protected:
            QNetworkReply *createRequest(Operation, const QNetworkRequest &, QIODevice *) override {
                return QNetworkAccessManager::createRequest(GetOperation, QNetworkRequest(QUrl("data:,")));
            }
        };
        return new Offline(parent);
    }
};
